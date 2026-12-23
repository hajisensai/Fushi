// BUG-4960：统计事实面的派生迁到 Rust（`ffc_stats_*`）后，与迁移前的 Dart 实现
// 逐条对拍；并钉住读库 + 派生不在调用方 isolate 执行。
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/stats/stat_derive.dart';
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:test/test.dart';

import 'stat_facts_parity_seed.dart';

Map<String, Object?> _snapshot(StatFacts f) => <String, Object?>{
  'daily': f.daily.map(statFactJson).toList(),
  'hourly': f.hourly.map(statFactJson).toList(),
  'sessions': f.sessions.map(studySessionJson).toList(),
  'dayTotals': <List<Object?>>[
    for (final StatDayTotal t in f.dayTotals)
      <Object?>[t.dateKey, t.chars, t.ms],
  ],
  'bookDayTotals': <List<Object?>>[
    for (final StatDayTotal t in f.bookDayTotals)
      <Object?>[t.dateKey, t.chars, t.ms],
  ],
  'activity': f.activityRows.map(activityRowJson).toList(),
};

/// 冻结向量里段是一条一行；日面 / 小时面现在把同一（媒体, 日, 小时）的段合成一条
/// （`stats.rs` `SegmentCell`）。这里按同一条规则把向量里的段行归并后再逐条比较：量求和、
/// 最后活跃取最大、落在首见位置，时长 / 字数 / 页数各自是否为正不同的不并。[skip] 是开头
/// 不参与的行数（小时面的 legacy 行：没有身份、但带小时）。
List<Object?> _foldSegments(List<Object?> rows, {int skip = 0}) {
  final List<List<Object?>> out = <List<Object?>>[];
  final Map<String, List<Object?>> cells = <String, List<Object?>>{};
  for (int i = 0; i < rows.length; i++) {
    final List<Object?> r = List<Object?>.of(rows[i]! as List<Object?>);
    final int hour = r[5]! as int;
    if (i < skip || hour < 0 || r[0] == kStatMediaReview) {
      out.add(r);
      continue;
    }
    final String cell = jsonEncode(<Object?>[
      ...r.take(6),
      for (int k = 6; k < 9; k++) (r[k]! as int) > 0,
    ]);
    final List<Object?>? into = cells[cell];
    if (into == null) {
      cells[cell] = r;
      out.add(r);
      continue;
    }
    for (int k = 6; k < 9; k++) {
      into[k] = (into[k]! as int) + (r[k]! as int);
    }
    into[9] = math.max(into[9]! as int, r[9]! as int);
  }
  return out;
}

/// 段行的先后在迁移前跟着 SQL 读出的顺序走（没有 ORDER BY，本就没有约定）；现在由段的
/// 内容决定（`stats.rs`：最早一段的开始时刻，再 uid），另有断言钉住。所以与冻结向量比较时
/// 只有开头 [legacy] 行按原序，段行按内容排过再比。
List<Object?> _segmentsByContent(List<Object?> rows, int legacy) => <Object?>[
  ...rows.take(legacy),
  ...rows.skip(legacy).map(jsonEncode).toList()..sort(),
];

/// 只把相邻、[at] 相同的行按内容排，别的先后不动。
List<Object?> _tiesByContent(List<Object?> rows, int Function(Object?) at) {
  final List<Object?> out = <Object?>[];
  for (int i = 0; i < rows.length;) {
    int j = i + 1;
    while (j < rows.length && at(rows[j]) == at(rows[i])) {
      j++;
    }
    out.addAll(rows.sublist(i, j).map(jsonEncode).toList()..sort());
    i = j;
  }
  return out;
}

Map<String, Object?> _comparable(
  Map<String, Object?> s,
  Map<String, int> startOf,
) {
  final List<Object?> daily = s['daily']! as List<Object?>;
  final List<Object?> hourly = s['hourly']! as List<Object?>;
  final int legacy = daily
      .takeWhile((Object? r) => ((r! as List<Object?>)[5]! as int) < 0)
      .length;
  List<Object?> byDay(String part) =>
      (s[part]! as List<Object?>).map(jsonEncode).toList()..sort();
  return <String, Object?>{
    ...s,
    'daily': _segmentsByContent(daily, legacy),
    'hourly': _segmentsByContent(
      hourly,
      hourly.length - (daily.length - legacy),
    ),
    // 按日合计的先后 = 日面里首次出现的先后（下面与日面对照）。
    'dayTotals': byDay('dayTotals'),
    'bookDayTotals': byDay('bookDayTotals'),
    // 会话里同一时刻开始的几段、活动流里同一时刻的几行，迁移前也跟着读出的顺序走；其余
    // 先后仍与向量逐条相同。
    'sessions': <Object?>[
      for (final Object? row in s['sessions']! as List<Object?>)
        <Object?>[
          ...(row! as List<Object?>).take(11),
          _tiesByContent(
            (row as List<Object?>)[11]! as List<Object?>,
            (Object? uid) => startOf[uid]!,
          ),
        ],
    ],
    'activity': _tiesByContent(
      s['activity']! as List<Object?>,
      (Object? row) => (row! as List<Object?>)[5]! as int,
    ),
  };
}

/// 冻结向量 [want] 归并后的样子；会话流 / 活动流 / 按日合计仍与向量逐条相同。
Map<String, Object?> _foldedWant(Map<String, Object?> want) {
  final List<Object?> daily = want['daily']! as List<Object?>;
  final List<Object?> hourly = want['hourly']! as List<Object?>;
  final int shared = daily
      .where((Object? r) => ((r! as List<Object?>)[5]! as int) >= 0)
      .length;
  return <String, Object?>{
    ...want,
    'daily': _foldSegments(daily),
    'hourly': _foldSegments(hourly, skip: hourly.length - shared),
  };
}

/// JSON 往返一次，让 int / String / null / 嵌套列表与 fixture 同形比较。
Object? _normalize(Object? v) => jsonDecode(jsonEncode(v));

void main() {
  late FushiDatabase db;
  late Map<String, Object?> fixture;

  setUpAll(() {
    fixture =
        jsonDecode(File(kStatParityFixture).readAsStringSync())
            as Map<String, Object?>;
  });

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    await seedStatParityDb(db);
  });

  tearDown(() async {
    debugStatFactsInline = false;
    await db.close();
  });

  test('fixture 覆盖了要对拍的形态', () {
    final Map<String, Object?> overview =
        fixture['overview']! as Map<String, Object?>;
    expect((overview['daily']! as List<Object?>).length, greaterThan(400));
    expect((overview['sessions']! as List<Object?>).length, greaterThan(150));
    final List<Object?> sessions = overview['sessions']! as List<Object?>;
    // 游戏骨架会话（带 galgame_sessions.id）与普通归并会话都在。
    expect(
      sessions.any((Object? s) => (s! as List<Object?>)[10] != null),
      isTrue,
    );
    expect(
      sessions.any((Object? s) => (s! as List<Object?>)[10] == null),
      isTrue,
    );
  });

  for (final (String name, Future<StatFacts> Function(FushiDatabase) load)
      in kStatParityScopes) {
    test('$name：与迁移前 Dart 实现（段按格归并后）逐条相同（后台 isolate 派生）', () async {
      final StatFacts facts = await load(db);
      expect(facts.derivedOnIsolate, kStatFactsIsolateDebugName);
      expect(facts.derivedOnIsolate, isNot(Isolate.current.debugName));
      final Map<String, Object?> got =
          _normalize(_snapshot(facts))! as Map<String, Object?>;
      final Map<String, Object?> frozen =
          fixture[name]! as Map<String, Object?>;
      final Map<String, Object?> want = _foldedWant(frozen);
      if (name == 'overview') {
        expect(
          (want['daily']! as List<Object?>).length,
          lessThan((frozen['daily']! as List<Object?>).length),
          reason: '用例里要真有同格的段',
        );
      }
      final Map<String, int> startOf = <String, int>{
        for (final StudySegmentRow s in await db.getStudySegments(
          allProfiles: true,
        ))
          s.uid: s.startAt,
      };
      final Map<String, Object?> gotRows = _comparable(got, startOf);
      final Map<String, Object?> wantRows = _comparable(want, startOf);
      for (final String part in want.keys) {
        expect(gotRows[part], wantRows[part], reason: '$name.$part');
      }
      // 按日合计与日面自洽（总览不再自己遍历日面求和）。
      expect(
        _normalize(<String, Object?>{
          'a': statDayTotalsJson(facts.daily),
          'b': statDayTotalsJson(facts.daily, bookOnly: true),
        }),
        <String, Object?>{'a': got['dayTotals'], 'b': got['bookDayTotals']},
      );
      // 切片用的 Dart 合计（上锁过滤 / 域页签）与 Rust 随加载算好的逐条相同。
      List<Object?> totals(Iterable<StatFact> daily) => <Object?>[
        for (final StatDayTotal t in statDayTotalsOf(daily))
          <Object?>[t.dateKey, t.chars, t.ms],
      ];
      expect(totals(facts.daily), got['dayTotals']);
      expect(totals(facts.dailyBooks), got['bookDayTotals']);
      // 段 / 复习两面共用同一条事实对象（与迁移前同形）。
      final Set<StatFact> daily = facts.daily.toSet();
      expect(
        facts.hourly.where((StatFact f) => f.hour >= 0 && f.mediaKey != ''),
        everyElement(isIn(daily)),
      );
    });
  }

  test('日面里段格子的先后 = 格子里最早一段的（开始时刻, uid）', () async {
    final StatFacts facts = await kStatParityScopes.first.$2(db);
    final int profile = await db.resolveActiveProfileId();
    final List<StudySegmentRow> segments =
        (await db.getStudySegments(profileId: profile))
          ..sort((StudySegmentRow a, StudySegmentRow b) {
            final int c = a.startAt.compareTo(b.startAt);
            return c != 0 ? c : a.uid.compareTo(b.uid);
          });
    String cell(
      String kind,
      String key,
      String title,
      String format,
      String day,
      int hour,
      int ms,
      int chars,
      int pages,
    ) => jsonEncode(<Object?>[
      kind, key, title, format, day, hour, ms > 0, chars > 0, pages > 0, //
    ]);
    final Set<String> want = <String>{
      for (final StudySegmentRow s in segments)
        if (s.durationMs > 0 || s.chars > 0 || s.pages > 0)
          cell(
            s.mediaKind,
            s.mediaKey,
            s.title,
            s.format,
            s.dateKey,
            s.hour,
            s.durationMs,
            s.chars,
            s.pages,
          ),
    };
    expect(<String>[
      for (final StatFact f in facts.daily)
        if (f.hour >= 0 && !f.isReview)
          cell(
            f.mediaKind,
            f.mediaKey,
            f.title,
            f.format,
            f.dateKey,
            f.hour,
            f.ms,
            f.chars,
            f.pages,
          ),
    ], want.toList());
  });

  test('inline 模式（只给 FakeAsync 界面测试用）结果与后台 isolate 相同', () async {
    final StatFacts background = await kStatParityScopes.first.$2(db);
    debugStatFactsInline = true;
    final StatFacts inline = await kStatParityScopes.first.$2(db);
    expect(inline.derivedOnIsolate, Isolate.current.debugName);
    expect(_normalize(_snapshot(inline)), _normalize(_snapshot(background)));
  });
}
