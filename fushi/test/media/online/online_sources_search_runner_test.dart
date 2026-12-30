import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/media/manga/library/online_manga_unavailable.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi/src/media/online/host/online_source_session.dart';
import 'package:fushi/src/media/online/online_source_exception.dart';
import 'package:fushi/src/media/online/online_sources_search_runner.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';

const MangaOnlineSourceRow _row = MangaOnlineSourceRow(
  mediaKind: 'manga',
  extensionPackage: 'pkg',
  sourceId: '1',
  name: 'Good',
  language: 'en',
  baseUrl: 'https://example.com',
  enabled: true,
  pinned: false,
  sortOrder: 0,
);

void main() {
  test('一个来源失败不拖累其余；每源回调一次', () async {
    final List<OnlineSearchRun<_FakeSession>> runs =
        <OnlineSearchRun<_FakeSession>>[
          _run('Good', <String>['a', 'b']),
          _run('Bad', const <String>[], error: const FormatException('down')),
          _run('Nothing', const <String>[]),
        ];
    final List<String> updated = <String>[];
    await searchOnlineSources<_FakeSession>(
      runs: runs,
      query: 'q',
      isCancelled: () => false,
      onRunUpdated: (OnlineSearchRun<_FakeSession> run) =>
          updated.add(run.name),
    );
    expect(
      runs.map((OnlineSearchRun<_FakeSession> run) => run.status),
      <OnlineSearchRunStatus>[
        OnlineSearchRunStatus.done,
        OnlineSearchRunStatus.failed,
        OnlineSearchRunStatus.empty,
      ],
    );
    expect(runs[0].items, <String>['a', 'b']);
    expect(runs[1].error, isFormatException);
    expect(updated, unorderedEquals(<String>['Good', 'Bad', 'Nothing']));
  });

  test('取消后不再改写运行态也不再回调，还在排队的源不再发请求（优化清单 manga-17c）', () async {
    bool cancelled = false;
    final List<OnlineSearchRun<_FakeSession>> runs =
        <OnlineSearchRun<_FakeSession>>[
          for (int i = 0; i < 4; i++)
            // 第一个源的请求一发出，这一轮就被取消（用户换了关键词）。
            _run('$i', <String>['x'], onFetch: () => cancelled = true),
        ];
    int updates = 0;
    await searchOnlineSources<_FakeSession>(
      runs: runs,
      query: 'q',
      isCancelled: () => cancelled,
      onRunUpdated: (_) => updates++,
      maxConcurrent: 1,
    );
    expect(
      runs.map((OnlineSearchRun<_FakeSession> run) => run.session.fetches),
      <int>[1, 0, 0, 0],
      reason: '排在后面的三个源不该再打出去',
    );
    expect(
      runs.map((OnlineSearchRun<_FakeSession> run) => run.status),
      everyElement(OnlineSearchRunStatus.loading),
    );
    expect(updates, 0);
  });

  test('prepare 取到的源默认筛选原样带进 search（PR #4724）', () async {
    const List<MihonFilter> defaults = <MihonFilter>[
      MihonFilter(
        name: 'Sort',
        kind: MihonFilterKind.select,
        state: 2,
        values: <String>['Latest', 'Popular', 'Rating'],
      ),
      MihonFilter(
        name: 'Completed',
        kind: MihonFilterKind.checkBox,
        state: true,
      ),
    ];
    final _CountingRuntime runtime = _CountingRuntime(filters: defaults);
    final MihonManager manager = await _mountManager(runtime);
    final List<OnlineSearchRun<MihonSourceSession>> runs =
        <OnlineSearchRun<MihonSourceSession>>[
          OnlineSearchRun<MihonSourceSession>(
            session: MihonSourceSession.forRow(manager, _row),
            name: _row.name,
          ),
        ];

    await searchOnlineSources<MihonSourceSession>(
      runs: runs,
      query: 'q',
      isCancelled: () => false,
      onRunUpdated: (_) {},
    );

    expect(runs.single.status, OnlineSearchRunStatus.empty);
    expect(runtime.filterFetches, 1, reason: '搜之前先 prepare() 取一次默认筛选');
    expect(runtime.searchedFilters, <List<MihonFilter>>[defaults]);
  });

  test('isMihonCloudflareError：类型化挑战包在 cause 链里也认（优化清单 manga-17d）', () {
    final MihonCloudflareChallengeException challenge =
        MihonCloudflareChallengeException(Uri.parse('https://example.com'));
    // 类型化异常的文案里没有「Cloudflare」这个大小写形态，只按文案会落到 error。
    expect(challenge.toString().contains('Cloudflare'), isFalse);
    expect(isMihonCloudflareError(challenge), isTrue);
    expect(
      isMihonCloudflareError(
        MihonRuntimeException('SEARCH_FAILED', 'wrapped', cause: challenge),
      ),
      isTrue,
    );
    expect(
      isMihonCloudflareError(
        OnlineMangaUnavailable(
          OnlineMangaUnavailableReason.runtimeFailure,
          'wrapped',
          cause: challenge,
        ),
      ),
      isTrue,
    );
    expect(
      isMihonCloudflareError(
        const MihonRuntimeException('SOURCE_HTTP_500', 'Manga source failed'),
      ),
      isFalse,
    );
  });

  test('isMihonCloudflareError：按文案判型', () {
    expect(isMihonCloudflareError(Exception('blocked by Cloudflare')), isTrue);
    expect(isMihonCloudflareError(Exception('timeout')), isFalse);
  });
}

OnlineSearchRun<_FakeSession> _run(
  String name,
  List<String> items, {
  Exception? error,
  void Function()? onFetch,
}) => OnlineSearchRun<_FakeSession>(
  session: _FakeSession(items, error: error, onFetch: onFetch),
  name: name,
);

class _FakeSession extends Fake implements OnlineSourceSession<String> {
  _FakeSession(this.items, {this.error, this.onFetch});

  final List<String> items;
  final Exception? error;
  final void Function()? onFetch;
  int fetches = 0;

  @override
  Future<void> prepare() async {}

  @override
  Future<OnlineBrowsePageResult<String>> fetch(
    OnlineBrowseQuery query,
    int page,
  ) async {
    fetches++;
    onFetch?.call();
    if (error case final Exception error) throw error;
    return (items: items, hasNextPage: false);
  }
}

/// 建一个只装了 `pkg` 扩展的 [MihonManager]，运行时换成 [runtime]。
Future<MihonManager> _mountManager(_CountingRuntime runtime) async {
  final FushiDatabase database = FushiDatabase.forTesting(
    NativeDatabase.memory(),
  );
  final Directory root = await Directory.systemTemp.createTemp(
    'fushi-global-search-',
  );
  final MihonManager manager = MihonManager(
    database: database,
    rootDirectory: root,
    runtime: runtime,
  );
  addTearDown(() async {
    manager.dispose();
    await database.close();
    await root.delete(recursive: true);
  });
  await database.upsertMangaExtension(
    MangaExtensionsCompanion.insert(
      packageName: 'pkg',
      name: 'Pkg',
      versionCode: 1,
      versionName: '1',
      libVersion: '1.5',
      language: 'all',
      apkPath: 'pkg.apk',
      apkSha256: 'x',
      signerSha256: 'y',
      installedAt: 0,
    ),
  );
  await manager.reload();
  return manager;
}

class _CountingRuntime extends Fake implements MihonRuntime {
  _CountingRuntime({this.filters = const <MihonFilter>[]});

  /// 源的默认筛选：全局搜索与浏览页 / AI 操作目录共用 MihonSourceSession，搜之前先
  /// prepare() 取它（PR #4724），再原样交给 [search]。
  final List<MihonFilter> filters;
  int filterFetches = 0;
  final List<List<MihonFilter>> searchedFilters = <List<MihonFilter>>[];

  @override
  Future<List<MihonFilter>> getFilters(
    MihonExtensionRef extension,
    MihonSource source, {
    List<MihonPreference> preferences = const <MihonPreference>[],
  }) async {
    filterFetches++;
    return filters;
  }

  @override
  Future<MihonMangaPage> search(
    MihonExtensionRef extension,
    MihonSource source, {
    required int page,
    required String query,
    List<MihonFilter> filters = const <MihonFilter>[],
    List<MihonPreference> preferences = const <MihonPreference>[],
  }) async {
    searchedFilters.add(filters);
    return const MihonMangaPage(items: <MihonManga>[], hasNextPage: false);
  }

  @override
  Future<void> dispose() async {}
}
