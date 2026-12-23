// 常驻派生状态的增量更新：写过几段之后只重读那几段，结果与整份重算逐项相等。
//
// 对照组是同一个库文件上的第二条连接：在它看来每一次提交都是「别的连接写的」，只有整份
// 重建一条路，所以它的结果就是整份重算。
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi_engine/stats/study_sessions.dart';
import 'package:test/test.dart';

import '../../../fushi_core/test/support/file_test_database.dart';
import 'stat_facts_parity_seed.dart';

const int _hourMs = 3600000;

/// 每一面的可比较形状。
Map<String, Object?> _snapshot(StatFacts f) => <String, Object?>{
  'daily': f.daily.map(statFactJson).toList(),
  'hourly': f.hourly.map(statFactJson).toList(),
  'sessions': f.sessions.map(studySessionJson).toList(),
  'activity': f.activityRows.map(activityRowJson).toList(),
  'dayTotals': statDayTotalsJson(f.daily),
  'dayTotalsOwn': <Object>[
    for (final t in f.dayTotals) <Object>[t.dateKey, t.chars, t.ms],
  ],
  'bookDayTotals': <Object>[
    for (final t in f.bookDayTotals) <Object>[t.dateKey, t.chars, t.ms],
  ],
  'epubs': <Object>[
    for (final EpubBookMeta e in f.epubRows)
      <Object>[e.bookKey, e.title, e.format],
  ],
  // 段内查词按组合计，组与组之间没有约定次序。
  'lookups': <String>[
    for (final LookupMiningCounterRow r in f.counters.lookupCounters)
      jsonEncode(<Object?>[
        r.id,
        r.sourceType,
        r.bookKey,
        r.title,
        r.dateKey,
        r.lookupCount,
        r.mineCount,
      ]),
  ]..sort(),
  'mining': <Object>[
    for (final MiningStatisticRow r in f.counters.mining)
      <Object>[r.sourceType, r.dateKey, r.count],
  ],
};

typedef _Request = ({StatFactsScope scope, int activity, bool counters});

const List<_Request> _requests = <_Request>[
  (scope: StatFactsScope.all, activity: 0, counters: false),
  (scope: StatFactsScope.all, activity: 0, counters: true),
  (scope: StatFactsScope.all, activity: 12, counters: false),
  (
    scope: StatFactsScope.domain(kActivityMediaBook),
    activity: 0,
    counters: true,
  ),
  (
    scope: StatFactsScope.domain(kActivityMediaVideo),
    activity: 5,
    counters: true,
  ),
  (
    scope: StatFactsScope.domain(kActivityMediaGame),
    activity: 30,
    counters: false,
  ),
];

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory dir;
  late FushiDatabase db;
  late FushiDatabase mirror;
  late _FailingReads reads;
  late int profileA;
  late int profileB;

  setUp(() async {
    debugStatFactsInline = true;
    dir = await Directory.systemTemp.createTemp('stat_incr_');
    final File file = File('${dir.path}/main.db');
    reads = _FailingReads();
    db = FushiDatabase.forTesting(
      fileTestNativeDatabase(file).interceptWith(reads),
    );
    Future<int> profile(String name) => db.insertProfile(
      ProfilesCompanion.insert(name: name, createdAt: 1, updatedAt: 1),
    );
    profileA = await profile('A');
    profileB = await profile('B');
    mirror = FushiDatabase.forTesting(fileTestNativeDatabase(file));
  });

  tearDown(() async {
    debugStatFactsInline = false;
    await db.close();
    await mirror.close();
    await dir.delete(recursive: true);
  });

  Future<StatFacts> load(
    FushiDatabase on, [
    _Request r = (scope: StatFactsScope.all, activity: 0, counters: false),
    int? profile,
  ]) => loadStatFacts(
    on,
    profileId: profile ?? profileA,
    scope: r.scope,
    activityLimit: r.activity,
    includeCounters: r.counters,
  );

  int uids = 0;
  StudySegmentsCompanion segment({
    String? uid,
    required DateTime at,
    String kind = kActivityMediaBook,
    String key = 'b0',
    String title = 'T',
    String device = 'd',
    int minutes = 5,
    int chars = 100,
    int pages = 0,
    int lookups = 0,
    int resetHour = 0,
    int? profile,
    int updatedAt = 1,
  }) => StudySegmentsCompanion.insert(
    uid: uid ?? 'u${uids++}',
    deviceId: device,
    mediaKind: kind,
    mediaKey: key,
    title: title,
    startAt: at.millisecondsSinceEpoch,
    endAt: at.millisecondsSinceEpoch + minutes * 60000,
    dateKey: StatCalendar(
      dayResetHour: resetHour,
      weekStartDay: DateTime.monday,
    ).dateKeyOf(at),
    hour: at.hour,
    durationMs: Value<int>(minutes * 60000),
    chars: Value<int>(chars),
    pages: Value<int>(pages),
    lookups: Value<int>(lookups),
    updatedAt: updatedAt,
    profileId: Value<int>(profile ?? profileA),
  );

  Future<void> expectSame(String reason, {List<_Request>? requests}) async {
    for (final _Request r in requests ?? _requests) {
      final Map<String, Object?> got = _snapshot(await load(db, r));
      final Map<String, Object?> want = _snapshot(await load(mirror, r));
      for (final String part in want.keys) {
        expect(got[part], want[part], reason: '$reason: $part of $r');
      }
    }
  }

  test('写一段：只重读那一段、不重建，新增 / 续写 / 删除都立刻看得到', () async {
    for (int i = 0; i < 300; i++) {
      await db.upsertStudySegment(
        segment(at: DateTime(2026, 1, 1 + i ~/ 4, 8 + i % 4 * 3)),
      );
    }
    final StatFactsService service = StatFactsService.of(db);
    final StatFacts first = await load(db);
    expect(service.residentRebuilds, 1);

    final DateTime now = DateTime(2026, 6, 1, 23, 58);
    for (int tick = 1; tick <= 5; tick++) {
      await db.upsertStudySegment(
        segment(uid: 'open', at: now, minutes: tick, chars: tick * 10),
      );
      final StatFacts f = await load(db);
      expect(
        f.daily.singleWhere((StatFact x) => x.dateKey == '2026-06-01').chars,
        tick * 10,
      );
      expect(f.sessions.first.chars, tick * 10);
    }
    expect(service.residentRebuilds, 1);
    expect(service.residentSegmentReads, 5);

    // 换一种请求也不重建：同一份状态、另一份快照。
    await load(db, _requests[3]);
    await load(db, _requests[2]);
    expect(service.residentRebuilds, 1);
    expect(service.residentSegmentReads, 5);

    await db.customStatement("DELETE FROM study_segments WHERE uid = 'open'");
    expect(_snapshot(await load(db)), _snapshot(first));
    expect(service.residentRebuilds, 1);
  });

  test('说不清变了哪些时整份重建：别的连接提交、变更挤出日志、内存压力', () async {
    await db.upsertStudySegment(segment(at: DateTime(2026, 1, 1, 9)));
    final StatFactsService service = StatFactsService.of(db);
    await load(db);
    expect(service.residentRebuilds, 1);

    await mirror.upsertStudySegment(segment(at: DateTime(2026, 1, 2, 9)));
    await expectSame('别的连接写的');
    expect(service.residentRebuilds, 2);

    await db.batch((Batch b) {
      for (int i = 0; i < kRowJournalCapacity + 10; i++) {
        b.insert(
          db.studySegments,
          segment(at: DateTime(2026, 2, 1).add(Duration(minutes: 7 * i))),
        );
      }
    });
    await expectSame('一次灌进来很多段');
    expect(service.residentRebuilds, 3);

    StatFactsService.releaseAllCached();
    await expectSame('放掉之后');
    expect(service.residentRebuilds, 4);
  });

  test('事务里读过、随后回滚：回滚掉的段不留在统计里', () async {
    await db.upsertStudySegment(segment(at: DateTime(2026, 1, 1, 9)));
    final Map<String, Object?> before = _snapshot(await load(db));
    await expectLater(
      db.transaction(() async {
        await db.upsertStudySegment(segment(at: DateTime(2026, 1, 2, 9)));
        expect((await load(db)).dayTotals, hasLength(2));
        throw StateError('rollback');
      }),
      throwsStateError,
    );
    expect(_snapshot(await load(db)), before);
    await db.upsertStudySegment(segment(at: DateTime(2026, 1, 3, 9)));
    await expectSame('回滚之后又写');
  });

  test('读到一半出错：错误交给调用方，下一次整份重建，不接着用半截状态', () async {
    await db.upsertStudySegment(segment(at: DateTime(2026, 1, 1, 9)));
    await load(db);
    await db.upsertStudySegment(segment(at: DateTime(2026, 1, 2, 9)));
    reads.failOn = 'FROM "study_segments"';
    await expectLater(load(db), throwsStateError);
    reads.failOn = null;
    await expectSame('恢复之后');
    expect(StatFactsService.of(db).residentRebuilds, 2);
  });

  test('并发的几种请求 + 期间的写入：每一份都停在写入之后', () async {
    for (int i = 0; i < 40; i++) {
      await db.upsertStudySegment(segment(at: DateTime(2026, 1, 1 + i, 9)));
    }
    debugStatFactsInline = false; // 真的走后台 isolate 借用状态。
    await Future.wait(<Future<Object?>>[
      for (final _Request r in _requests) load(db, r),
      db.upsertStudySegment(segment(at: DateTime(2026, 3, 1, 9))),
      for (final _Request r in _requests) load(db, r, profileB),
    ]);
    await db.batch((Batch b) {
      for (int i = 0; i < 200; i++) {
        b.insert(
          db.studySegments,
          segment(at: DateTime(2026, 4, 1).add(Duration(hours: i))),
        );
      }
    });
    await expectSame('200 段走后台补');
    expect((await load(db)).derivedOnIsolate, kStatFactsIsolateDebugName);
    expect(
      StatFactsService.of(db).residentRebuilds,
      2,
      reason: '两个 Profile 各建一次',
    );
  });

  for (int seed = 0; seed < 6; seed++) {
    test('随机操作序列：增量与整份重算逐项相等（seed $seed）', () async {
      final Random r = Random(seed);
      final DateTime origin = DateTime(2026, 3, 1);
      // 集中在十来天里、多半挨着午夜：同格 / 同会话 / 跨日界都常见。
      DateTime moment() => origin.add(
        Duration(
          days: r.nextInt(12),
          hours: <int>[0, 1, 3, 4, 12, 22, 23][r.nextInt(7)],
          minutes: r.nextInt(60),
        ),
      );
      const List<String> kinds = <String>[
        kActivityMediaBook,
        kActivityMediaBook,
        kActivityMediaVideo,
        kActivityMediaGame,
      ];
      int resetHour = 0;
      StudySegmentsCompanion any({String? uid, int? updatedAt}) {
        final String kind = kinds[r.nextInt(kinds.length)];
        final bool zero = r.nextInt(8) == 0;
        return segment(
          uid: uid,
          at: moment(),
          kind: kind,
          // 空身份 = 只有标题的段。
          key: r.nextInt(9) == 0 ? '' : '${kind[0]}${r.nextInt(3)}',
          title: 'T${r.nextInt(3)}',
          device: 'd${r.nextInt(2)}',
          minutes: zero || kind == kActivityMediaGame ? 0 : r.nextInt(40),
          chars: zero ? 0 : r.nextInt(3) * 50,
          pages: r.nextInt(3),
          lookups: r.nextInt(3),
          resetHour: resetHour,
          profile: r.nextInt(6) == 0 ? profileB : profileA,
          updatedAt: updatedAt ?? 1,
        );
      }

      Future<List<String>> someUids(int n) async => <String>[
        for (final QueryRow q
            in await db
                .customSelect('SELECT uid FROM study_segments ORDER BY uid')
                .get())
          if (r.nextInt(100) < n) q.read<String>('uid'),
      ];

      final List<(String, Future<void> Function())>
      ops = <(String, Future<void> Function())>[
        ('开新段', () => db.upsertStudySegment(any())),
        (
          '续写已有段（换起止 / 日 / 媒体都可能）',
          () async {
            final List<String> u = await someUids(100);
            if (u.isEmpty) return;
            await db.upsertStudySegment(any(uid: u[r.nextInt(u.length)]));
          },
        ),
        (
          '同步倒灌一批旧段',
          () async => db.upsertStudySegmentsIfNewer(<StudySegmentsCompanion>[
            for (int i = r.nextInt(30); i >= 0; i--) any(updatedAt: 5),
            for (final String u in await someUids(10))
              any(uid: u, updatedAt: r.nextInt(10)),
          ]),
        ),
        (
          '对端墓碑',
          () => db.applyStudySegmentTombstone(
            mediaKind: kActivityMediaBook,
            mediaKey: 'b${r.nextInt(3)}',
            deletedAt: moment().millisecondsSinceEpoch,
            profileId: profileA,
          ),
        ),
        (
          '删视频的段',
          () async => db.customStatement(
            'DELETE FROM study_segments WHERE media_kind = ? '
            'AND media_key = ?',
            <Object>[kActivityMediaVideo, 'v${r.nextInt(3)}'],
          ),
        ),
        (
          '改绑媒体',
          () => db.customStatement(
            'UPDATE study_segments SET media_key = ?, title = ? '
            "WHERE media_kind = 'book' AND media_key = ?",
            <Object>['b${r.nextInt(3)}', 'T9', 'b${r.nextInt(3)}'],
          ),
        ),
        (
          '改时区 / 日界后重分桶',
          () async {
            resetHour = r.nextInt(6);
            await db.setPref(kStatDayResetHourPrefKey, '$resetHour');
            await db.transaction(() async {
              for (final StudySegmentRow s in await db.getStudySegmentsByUids(
                (await someUids(40)).toSet(),
              )) {
                final DateTime at = DateTime.fromMillisecondsSinceEpoch(
                  s.startAt,
                ).add(Duration(hours: r.nextInt(3)));
                await db.customStatement(
                  'UPDATE study_segments SET date_key = ?, hour = ? '
                  'WHERE uid = ?',
                  <Object>[
                    StatCalendar(
                      dayResetHour: resetHour,
                      weekStartDay: DateTime.monday,
                    ).dateKeyOf(at),
                    at.hour,
                    s.uid,
                  ],
                );
              }
            });
          },
        ),
        (
          '编辑一次会话（挪日期 + 改字数）',
          () async {
            final List<StudySession> all = (await load(db)).sessions;
            if (all.isEmpty) return;
            await applyStudySessionEdit(
              db,
              all[r.nextInt(all.length)],
              StudySessionEdit(date: moment(), chars: r.nextInt(500)),
            );
          },
        ),
        (
          '删一次会话（段写零 + 删骨架）',
          () async {
            final List<StudySession> all = (await load(db)).sessions;
            if (all.isEmpty) return;
            final StudySession s = all[r.nextInt(all.length)];
            await db.deleteStudySession(
              segmentUids: s.segmentUids.toSet(),
              gameSessionId: s.gameSessionId,
            );
          },
        ),
        (
          '段换 Profile',
          () => db.customStatement(
            'UPDATE study_segments SET profile_id = ? WHERE media_key = ?',
            <Object>[r.nextBool() ? profileA : profileB, 'b${r.nextInt(3)}'],
          ),
        ),
        (
          '玩一局',
          () {
            final int start = moment().millisecondsSinceEpoch;
            final int end = start + r.nextInt(5) * _hourMs + 60000;
            return db.customStatement(
              'INSERT INTO galgame_sessions (game_id, game_title, start_ms, '
              'end_ms, duration_seconds, date_key, profile_id) '
              "VALUES (?, 'snap', ?, ?, ?, ?, ?)",
              <Object>[
                'g${r.nextInt(3)}',
                start,
                end,
                (end - start) ~/ 1000,
                '2026-03-0${1 + r.nextInt(9)}',
                profileA,
              ],
            );
          },
        ),
        (
          '加 / 改游戏名',
          () => db.customStatement(
            'INSERT OR REPLACE INTO galgames '
            "(id, name, exe_path, workdir, added_at) VALUES (?, ?, '', '', 1)",
            <Object>['g${r.nextInt(3)}', 'G${r.nextInt(100)}'],
          ),
        ),
        (
          '导入 / 改书名',
          () => db.customStatement(
            'INSERT OR REPLACE INTO epub_books (book_key, title, '
            'epub_path, extract_dir, chapter_count, chapters_json, '
            "imported_at) VALUES (?, ?, 'a', '', 1, '[]', 1)",
            <Object>['b${r.nextInt(3)}', 'T${r.nextInt(4)}'],
          ),
        ),
        (
          'legacy 日行 / 小时行',
          () async {
            final String day = '2026-03-0${1 + r.nextInt(9)}';
            await db.customStatement(
              'INSERT OR REPLACE INTO reading_statistics (title, date_key, '
              'characters_read, reading_time_ms, last_statistic_modified) '
              'VALUES (?, ?, ?, 1000, 1)',
              <Object>['T${r.nextInt(4)}', day, r.nextInt(99)],
            );
            await db.customStatement(
              'INSERT OR REPLACE INTO video_hourly_logs '
              '(date_key, hour, watch_time_ms) VALUES (?, ?, ?)',
              <Object>[day, r.nextInt(24), r.nextInt(9999)],
            );
          },
        ),
        (
          'legacy 活动行 / 查词计数',
          () async {
            final DateTime at = moment();
            await db.customStatement(
              'INSERT INTO activity_events (event_type, media_type, title, '
              'media_key, date_key, timestamp_ms, chars_delta) '
              "VALUES (?, 'game', 'E', ?, '2026-03-05', ?, 7)",
              <Object>[
                r.nextBool() ? kActivityGame : kActivityAdded,
                'g${r.nextInt(3)}',
                at.millisecondsSinceEpoch,
              ],
            );
            await db.customStatement(
              'INSERT OR REPLACE INTO lookup_mining_counters '
              '(source_type, date_key, book_key, lookup_count) '
              "VALUES ('book', '2026-03-05', ?, ?)",
              <Object>['b${r.nextInt(3)}', r.nextInt(9)],
            );
          },
        ),
      ];
      await db.upsertStudySegmentsIfNewer(<StudySegmentsCompanion>[
        for (int i = 0; i < 60; i++) any(),
      ]);
      for (int step = 0; step < 60; step++) {
        final List<String> done = <String>[];
        for (int n = 1 + r.nextInt(3); n > 0; n--) {
          final (String name, Future<void> Function() run) =
              ops[r.nextInt(ops.length)];
          done.add(name);
          await run();
        }
        // 每步随机要几种请求：没被要到的快照隔几步再从它自己那份往前补。
        await expectSame(
          'seed $seed step $step ${done.join(' + ')}',
          requests: <_Request>[
            for (final _Request q in _requests)
              if (r.nextInt(3) > 0) q,
          ],
        );
      }
      await expectSame('seed $seed 收尾');
      expect(
        StatFactsService.of(db).residentRebuilds,
        1,
        reason: '本连接自己写的，从头到尾只建一次',
      );
    });
  }
}

/// 让含 [failOn] 的 SELECT 抛错。
final class _FailingReads extends QueryInterceptor {
  String? failOn;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    final String? needle = failOn;
    if (needle != null && statement.contains(needle)) {
      throw StateError('read failed');
    }
    return super.runSelect(executor, statement, args);
  }
}
