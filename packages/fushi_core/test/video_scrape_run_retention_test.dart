import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:sqlite3/common.dart' show CommonDatabase;
import 'package:test/test.dart';

/// 记下发给 sqlite 的读写语句。
final class _StatementLog extends QueryInterceptor {
  final List<String> statements = <String>[];

  @override
  Future<int> runUpdate(QueryExecutor e, String sql, List<Object?> args) {
    statements.add(sql);
    return super.runUpdate(e, sql, args);
  }

  @override
  Future<int> runDelete(QueryExecutor e, String sql, List<Object?> args) {
    statements.add(sql);
    return super.runDelete(e, sql, args);
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor e,
    String sql,
    List<Object?> args,
  ) {
    statements.add(sql);
    return super.runSelect(e, sql, args);
  }
}

/// 视频刮削运行记录的保留上限：每个来源的自动巡检，全部成功的与失败的各留最近 50 条，
/// 其余一律不删。
void main() {
  const int kept = 50;
  late FushiDatabase db;
  late _StatementLog log;
  late int sourceA;
  late int sourceB;
  int clock = 1000;

  Future<int> source(String label) => db.insertMediaSource(
    MediaSourcesCompanion.insert(
      label: label,
      mediaKind: 'video',
      rootPath: 'D:\\$label',
      createdAt: 1,
    ),
  );

  Future<int> run(
    int? sourceId, {
    String scope = 'sweep',
    String status = 'completed',
    int failed = 0,
    int pending = 0,
  }) => db.insertVideoSourceScrapeRun(
    VideoSourceScrapeRunsCompanion.insert(
      sourceId: Value<int?>(sourceId),
      scope: scope,
      status: status,
      failedWorks: Value<int>(failed),
      pendingConfirmations: Value<int>(pending),
      startedAt: ++clock,
      updatedAt: clock,
    ),
  );

  Future<int> finish(int? sourceId) async {
    final int id = await run(sourceId, status: 'running');
    await db.finishVideoSourceScrapeRun(
      id,
      const VideoSourceScrapeRunsCompanion(status: Value<String>('completed')),
    );
    return id;
  }

  Future<List<int>> ids({int? sourceId}) async => <int>[
    for (final VideoSourceScrapeRunRow r in await db.getVideoSourceScrapeRuns(
      sourceId: sourceId,
      limit: 10000,
    ))
      r.id,
  ];

  setUp(() async {
    log = _StatementLog();
    db = FushiDatabase.forTesting(
      NativeDatabase.memory(
        setup: (CommonDatabase raw) => raw.execute('PRAGMA foreign_keys = ON'),
      ).interceptWith(log),
    );
    sourceA = await source('A');
    sourceB = await source('B');
  });
  tearDown(() => db.close());

  test('旧库积压：第一次运行结束就把每个来源裁到最近 50 条', () async {
    final List<int> a = <int>[for (int i = 0; i < 70; i++) await run(sourceA)];
    final List<int> b = <int>[for (int i = 0; i < 53; i++) await run(sourceB)];
    final List<int> none = <int>[for (int i = 0; i < 51; i++) await run(null)];

    final int finished = await finish(sourceA);

    expect(await ids(sourceId: sourceA), <int>[
      finished,
      ...a.reversed.take(kept - 1),
    ], reason: '刚结束的这条算在保留的 50 条里，列表顺序不变');
    expect(await ids(sourceId: sourceB), b.reversed.take(kept));
    expect(
      (await ids()).where(none.contains),
      none.reversed.take(kept),
      reason: '无来源那一组单独计数',
    );
  });

  test('待确认 / 没有失败项的中断与取消 / 正在跑 / 手动发起的都不删', () async {
    final List<int> protected = <int>[
      for (int i = 0; i < 60; i++) ...<int>[
        await run(sourceA, pending: 1),
        await run(sourceA, failed: 1, pending: 1),
        await run(sourceA, status: 'interrupted'),
        await run(sourceA, status: 'cancelled'),
        await run(sourceA, scope: 'work', failed: 1),
        await run(sourceA, scope: 'source', failed: 1),
        await run(sourceA, status: 'running', failed: 1),
      ],
    ];
    for (int i = 0; i < 60; i++) {
      await run(sourceA);
    }

    await finish(sourceA);

    expect(await ids(sourceId: sourceA), containsAll(protected));
    expect(await db.countVideoSourceScrapeRuns(), protected.length + kept);
    expect(await db.hasRunningVideoSourceScrapeRun(), isTrue);
  });

  test('失败的巡检每个来源也留最近 50 条，与成功的分开计数，回看窗口原样', () async {
    final List<int> a = <int>[
      for (int i = 0; i < 25; i++) ...<int>[
        await run(sourceA, failed: 1),
        await run(sourceA, status: 'failed'),
        await run(sourceA, status: 'interrupted', failed: 1),
        await run(sourceA, status: 'cancelled', failed: 1),
      ],
    ];
    final List<int> b = <int>[
      for (int i = 0; i < 53; i++) await run(sourceB, failed: 1),
    ];
    final List<int> none = <int>[
      for (int i = 0; i < 51; i++) await run(null, failed: 1),
    ];
    final List<int> succeeded = <int>[
      for (int i = 0; i < 60; i++) await run(sourceA),
    ];
    Future<List<int>> window(int? sourceId) async => <int>[
      for (final VideoSourceScrapeRunRow r
          in await db.getUnresolvedVideoSourceScrapeRuns(sourceId: sourceId))
        r.id,
    ];
    final List<List<int>> before = <List<int>>[
      for (final int? s in <int?>[sourceA, sourceB, null]) await window(s),
    ];

    final int finished = await finish(sourceA);

    expect(await ids(sourceId: sourceA), <int>[
      finished,
      ...succeeded.reversed.take(kept - 1),
      ...a.reversed.take(kept),
    ], reason: '更新的成功巡检再多也不挤掉失败记录');
    expect(await ids(sourceId: sourceB), b.reversed.take(kept));
    expect((await ids()).where(none.contains), none.reversed.take(kept));
    expect(before, everyElement(hasLength(20)));
    expect(<List<int>>[
      for (final int? s in <int?>[sourceA, sourceB, null]) await window(s),
    ], before);
  });

  test('被裁运行名下的 sidecar 所有权记录保留，只断开 run_id', () async {
    final int oldest = await run(sourceA);
    await db.customStatement(
      'INSERT INTO video_sidecar_artifacts '
      '(source_id, run_id, artifact_kind, path, sha256, generator_version, '
      'write_policy, created_at, updated_at) '
      "VALUES (?, ?, 'nfo', 'fushi-ext:D:/A/a.nfo', 'x', '1', 'missing', 1, 1)",
      <Object?>[sourceA, oldest],
    );
    for (int i = 0; i < kept; i++) {
      await run(sourceA);
    }
    await finish(sourceA);

    expect(await db.getVideoSourceScrapeRun(oldest), isNull);
    final VideoSidecarArtifactRow artifact =
        (await db.getVideoSidecarArtifacts()).single;
    expect(artifact.runId, isNull);
    expect(artifact.sourceId, sourceA);
  });

  test('写终态与裁剪在同一事务：裁剪失败时终态也不落', () async {
    for (int i = 0; i < kept + 1; i++) {
      await run(sourceA);
    }
    await db.customStatement(
      'CREATE TRIGGER refuse_prune BEFORE DELETE ON video_source_scrape_runs '
      "BEGIN SELECT RAISE(ABORT, 'refused'); END",
    );
    await expectLater(finish(sourceA), throwsA(anything));
    expect(await db.hasRunningVideoSourceScrapeRun(), isTrue);
  });

  test('积压多少条都是一条更新加一条删除，不把记录读出来', () async {
    for (int i = 0; i < 120; i++) {
      await run(sourceA);
    }
    final int id = await run(sourceA, status: 'running');
    log.statements.clear();
    await db.finishVideoSourceScrapeRun(
      id,
      const VideoSourceScrapeRunsCompanion(status: Value<String>('completed')),
    );
    expect(
      log.statements.where((String s) => s.contains('scrape_runs')),
      hasLength(2),
    );
    expect(
      log.statements.where((String s) => s.trimLeft().startsWith('SELECT')),
      isEmpty,
    );
  });

  test('计数查询不读记录内容', () async {
    final int excluded = await run(sourceA);
    await run(sourceB);
    log.statements.clear();
    expect(await db.countVideoSourceScrapeRuns(), 2);
    expect(await db.countVideoSourceScrapeRuns(excludingId: excluded), 1);
    expect(log.statements, everyElement(contains('COUNT(')));
  });
}
