import 'dart:io';

import 'package:drift/drift.dart' show GenerationContext;
import 'package:drift/native.dart';
import 'package:fushi_core/src/database/database_sql_keys.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

void main() {
  test('BUG-5792: 数据库集合谓词必须经单绑定入口，包含 NOT IN 及表达式形式', () {
    final RegExp raw = RegExp(r'\.\s*is(?:Not)?In(?:Exp)?\s*\(');
    final List<String> bad = <String>[];
    for (final File file in Directory(
      'lib/src/database',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart') ||
          file.path.endsWith('.g.dart') ||
          file.path.endsWith('database_sql_keys.dart')) {
        continue;
      }
      final String source = file.readAsStringSync();
      for (final RegExpMatch m in raw.allMatches(source)) {
        bad.add(
          '${file.path}:${source.substring(0, m.start).split('\n').length}',
        );
      }
    }
    expect(bad, isEmpty, reason: '使用 isInKeys 或 isNotInKeys，禁止展开无界绑定参数');
  });
  late FushiDatabase db;
  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });
  tearDown(() => db.close());
  const int count = 40000;
  const String special = '词条 "A" / 𠮷 ?';
  final Set<String> keys = <String>{
    'first',
    for (int i = 0; i < count; i++) 'id-$i',
    special,
  };
  test('每个键集合最多一个绑定，无论长度、空集或取反', () {
    for (final int n in <int>[0, 1, 2, 999, 32766, 40000]) {
      final GenerationContext context = GenerationContext.fromDb(db);
      db.studySegments.uid.isInKeys(keys.take(n)).writeInto(context);
      db.webBrowserHistory.id
          .isNotInKeys(Iterable<int>.generate(n))
          .writeInto(context);
      expect(context.boundVariables, hasLength(n == 0 ? 0 : 2));
    }
  });
  test('超过 32766 的统计段 uid 和裁剪后的制卡句子，集合首尾都命中', () async {
    for (final String key in <String>['first', 'other', special]) {
      await db.customStatement(
        'INSERT INTO study_segments (uid, device_id, media_kind, media_key, title, start_at, end_at, date_key, hour, updated_at) VALUES (?, ?, ?, ?, ?, 1, 2, ?, 0, 3)',
        <Object>[key, 'device', 'book', 'book1', 'title', '2026-12-01'],
      );
      await db.customStatement(
        'INSERT INTO mined_sentences (source, sentence, date_key, created_at) VALUES (?, ?, ?, 1)',
        <Object>['book', ' $key ', '2026-12-01'],
      );
    }
    expect(
      (await db.getStudySegmentsByUids(keys)).map((e) => e.uid),
      unorderedEquals(<String>['first', special]),
    );
    expect(
      (await db.getMinedSentenceOrigins(keys)).map((e) => e.sentence),
      unorderedEquals(<String>['first', special]),
    );
  });
  test('同一语句中两个集合，NOT IN 保留全局排序和 LIMIT', () async {
    for (final (int time, String scene) in <(int, String)>[
      (1, 'old'),
      (2, 'keep'),
      (3, 'first'),
      (4, special),
    ]) {
      await db.customStatement(
        "INSERT INTO ai_agent_sessions (id,title,scene,payload_json,created_at,updated_at) VALUES (?, ?, ?, '{}', ?, ?)",
        <Object>[scene, scene, scene, time, time],
      );
    }
    final rows = await db.listAiAgentSessionSummaries(
      profileUid: 'profile',
      excludeScenes: keys,
      limit: 1,
    );
    expect(rows.single.title, 'keep');
  });
  test('大集合修改、重复键和事务回滚保留一条语句的语义', () async {
    for (final String key in <String>['first', 'other', special]) {
      await db.customStatement(
        'INSERT INTO update_feed_entries (entry_id, kind, target_key, title, discovered_at) VALUES (?, ?, ?, ?, 1)',
        <Object>[key, 'book', 'book1', 'title'],
      );
    }
    expect(
      await db.markUpdateFeedEntriesSeen(keys.followedBy(keys), seenAt: 9),
      2,
    );
    expect(await db.markUpdateFeedEntriesSeen(keys, seenAt: 12), 0);
    await expectLater(
      db.transaction<void>(() async {
        expect(await db.deleteUpdateFeedEntries(keys), 2);
        throw StateError('rollback');
      }),
      throwsStateError,
    );
    expect((await db.getUpdateFeedEntry(special))!.seenAt, 9);
    expect(await db.deleteUpdateFeedEntries(keys), 2);
    expect((await db.updateFeedEntriesPage()).single.entryId, 'other');
  });
  test('整数大集合保留 64 位精度、漏选标签不满足全包含', () async {
    const int large = 9007199254740993;
    for (final int id in <int>[1, large, large - 1]) {
      await db.customStatement(
        'INSERT INTO web_browser_history (id,url,last_visited_at) VALUES (?, ?, 1)',
        <Object>[id, 'https://example.org/$id'],
      );
    }
    final Set<int> ids = <int>{for (int i = 1; i <= count; i++) i, large};
    await db.deleteWebBrowserHistoryByIds(ids, deletedAt: 3);
    expect((await db.select(db.webBrowserHistory).get()).single.id, large - 1);
    expect(await db.getBookKeysForAllTags(ids), isEmpty);
  });
}
