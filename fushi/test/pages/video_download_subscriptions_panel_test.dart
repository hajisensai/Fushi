import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart'
    show VideoDownloadPipelineActionRequired;
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart'
    show VideoDownloadSubscriptionConfigIssue;
import 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart'
    show HostSubscriptionRejected;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/downloads/download_action_feedback.dart';
import 'package:fushi/src/media/downloads/subscription_episodes.dart';
import 'package:fushi/src/pages/implementations/video_download_subscriptions_panel.dart';

import 'browse/browse_shell_harness.dart';

import '../helpers/shortcut_scope.dart';

VideoDownloadSubscriptionRow _subscription({
  bool enabled = true,
  String? lastError = 'Indexer temporarily unavailable; token was redacted.',
}) => VideoDownloadSubscriptionRow(
  subscriptionId: 'subscription-1',
  resourceProvider: 'nyaa:default',
  metadataProvider: 'anilist',
  externalId: '100',
  mediaKind: 'tv',
  discoveryCategory: 'anime',
  title: 'A deliberately long anime subscription title for narrow screens',
  year: 2026,
  season: 1,
  coverUrl: null,
  searchQuery: 'Example anime',
  filterJson:
      '{"strict":true,"releaseGroup":"Group",'
      '"resolution":"1080p","trusted":true}',
  mode: 'ongoing',
  startAfterEpisode: 3,
  backendKind: 'embedded',
  backendProfileId: null,
  fingerprint: 'embedded-test',
  category: 'fushi-video',
  targetSourceId: null,
  collectionId: null,
  organizationPolicy: 'library',
  subtitlePolicy: 'bestEffort',
  enabled: enabled,
  nextCheckAt: null,
  claimedBy: null,
  claimExpiresAt: null,
  retryCount: 0,
  lastCheckedAt: DateTime.utc(2026, 8, 9).millisecondsSinceEpoch,
  lastMatchedAt: null,
  fulfilledAt: null,
  lastError: lastError,
  createdAt: 1,
  updatedAt: 2,
);

Future<void> _pump(
  WidgetTester tester, {
  required List<VideoDownloadSubscriptionRow> subscriptions,
  required VideoDownloadSubscriptionToggle onToggle,
  required VideoDownloadSubscriptionAction onCheck,
  required VideoDownloadSubscriptionAction onDelete,
  Size size = const Size(360, 720),
  Map<String, List<VideoDownloadSubscriptionItemRow>> items =
      const <String, List<VideoDownloadSubscriptionItemRow>>{},
  Map<String, VideoDownloadJobRow> jobs = const <String, VideoDownloadJobRow>{},
  Map<String, SubscriptionSeasonFacts> seasonFacts =
      const <String, SubscriptionSeasonFacts>{},
  VideoDownloadSubscriptionAction? onEdit,
  VideoDownloadSubscriptionEpisodeRetry? onRetryEpisode,
  VoidCallback? onOpenDiscover,
  BrowseSkin skin = BrowseSkin.fushi,
}) async {
  await pumpBrowseShell(
    tester,
    withShortcutScope(
      VideoDownloadSubscriptionsView(
        subscriptions: subscriptions,
        checkingAll: false,
        onCheckAll: () async {},
        onToggle: onToggle,
        onCheck: onCheck,
        onDelete: onDelete,
        onEdit: onEdit,
        items: items,
        jobs: jobs,
        seasonFacts: seasonFacts,
        onRetryEpisode: onRetryEpisode,
        onOpenDiscover: onOpenDiscover,
        now: DateTime(2026, 8, 10),
      ),
    ),
    skin: skin,
    size: size,
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String key) async {
  final Finder target = find.byKey(ValueKey<String>(key));
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  test('strict filter summary is ordered and ignores unknown fields', () {
    expect(
      videoDownloadSubscriptionFilterSummary(
        '{"token":"secret","codec":"HEVC","resolution":"1080p",'
        '"releaseGroup":"Group","trusted":true}',
      ),
      <String>['Group', '1080p', 'HEVC', t.anime_download_trusted_only],
    );
    expect(videoDownloadSubscriptionFilterSummary('invalid'), isEmpty);
  });

  testWidgets('v78 subscription is manageable without narrow-screen overflow', (
    WidgetTester tester,
  ) async {
    final List<String> actions = <String>[];
    final VideoDownloadSubscriptionRow subscription = _subscription();
    await _pump(
      tester,
      subscriptions: <VideoDownloadSubscriptionRow>[subscription],
      onToggle: (VideoDownloadSubscriptionRow row, bool enabled) async =>
          actions.add('toggle:${row.subscriptionId}:$enabled'),
      onCheck: (VideoDownloadSubscriptionRow row) async =>
          actions.add('check:${row.subscriptionId}'),
      onDelete: (VideoDownloadSubscriptionRow row) async =>
          actions.add('delete:${row.subscriptionId}'),
    );

    // 规则写成行里的一句话，不再是一排标签。
    expect(find.textContaining('Group'), findsOneWidget);
    expect(find.textContaining('1080p'), findsOneWidget);
    expect(find.textContaining(t.anime_download_trusted_only), findsOneWidget);
    expect(
      find.textContaining('Indexer temporarily unavailable'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    // 窄屏的「立即检查 / 删除」在行的展开区里。
    await _tap(tester, 'video-subscription-expand-subscription-1');
    await _tap(tester, 'video-subscription-check-subscription-1');
    await tester.tap(
      find.byKey(
        const ValueKey<String>('video-subscription-toggle-subscription-1'),
      ),
    );
    await tester.pumpAndSettle();
    await _tap(tester, 'video-subscription-delete-inline-subscription-1');

    expect(actions, <String>[
      'check:subscription-1',
      'toggle:subscription-1:false',
      'delete:subscription-1',
    ]);
    expect(tester.takeException(), isNull);
  });

  // 拼贴改版：可信规则不再把原始布尔拼成「可信: false」。
  test('trust rules read as human labels, unrestricted emits no tag', () {
    expect(
      videoDownloadSubscriptionFilterSummary('{"trusted":false}'),
      <String>[t.subscription_rule_untrusted_only],
    );
    expect(
      videoDownloadSubscriptionFilterSummary('{"trustedOnly":true}'),
      <String>[t.anime_download_trusted_only],
    );
    expect(
      videoDownloadSubscriptionFilterSummary('{"trustedOnly":false}'),
      isEmpty,
    );
  });

  // 引擎配置错误（冻结的英文诊断串）按分类映射成本地化文案，不直透 UI。
  test('engine configuration errors map to localized labels', () {
    expect(
      videoDownloadSubscriptionErrorLabel(
        VideoDownloadSubscriptionConfigIssue.targetSourceUnavailable.message,
      ),
      t.download_subscription_error_target_source,
    );
    for (final VideoDownloadSubscriptionConfigIssue issue
        in VideoDownloadSubscriptionConfigIssue.values) {
      expect(
        videoDownloadSubscriptionErrorLabel(issue.message),
        isNot(issue.message),
        reason: '${issue.name} must not surface the raw English string',
      );
    }
    expect(
      videoDownloadSubscriptionErrorLabel('nyaa timeout: upstream slow'),
      'nyaa timeout: upstream slow',
    );
  });

  testWidgets('target-source error shows the localized line, not English', (
    WidgetTester tester,
  ) async {
    await _pump(
      tester,
      subscriptions: <VideoDownloadSubscriptionRow>[
        _subscription(
          lastError: VideoDownloadSubscriptionConfigIssue
              .targetSourceUnavailable
              .message,
        ),
      ],
      onToggle: (_, __) async {},
      onCheck: (_) async {},
      onDelete: (_) async {},
    );
    expect(
      find.text(t.download_subscription_error_target_source),
      findsOneWidget,
    );
    expect(
      find.text('The subscription target source is unavailable'),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty v78 subscription state is explicit', (
    WidgetTester tester,
  ) async {
    await _pump(
      tester,
      subscriptions: const <VideoDownloadSubscriptionRow>[],
      onToggle: (_, __) async {},
      onCheck: (_) async {},
      onDelete: (_) async {},
    );

    expect(find.text(t.download_subscription_empty_title), findsOneWidget);
    expect(find.text(t.download_subscription_empty_body), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('宽屏：左栏筛选 + 列表铺满右侧，行尾直接给检查与菜单', (WidgetTester tester) async {
    final List<String> actions = <String>[];
    await _pump(
      tester,
      size: const Size(1400, 800),
      subscriptions: <VideoDownloadSubscriptionRow>[_subscription()],
      onToggle: (_, __) async {},
      onCheck: (_) async => actions.add('check'),
      onDelete: (_) async => actions.add('delete'),
      onEdit: (_) async => actions.add('edit'),
    );

    for (final SubscriptionFilter filter in SubscriptionFilter.values) {
      expect(
        find.byKey(
          ValueKey<String>('browse-subscriptions-rail-${filter.name}'),
        ),
        findsOneWidget,
      );
    }
    final Rect card = tester.getRect(
      find.byKey(
        const ValueKey<String>('video-subscription-card-subscription-1'),
      ),
    );
    expect(card.width, greaterThan(1000), reason: '列表铺满左栏右边的整块');
    await _tap(tester, 'video-subscription-check-subscription-1');
    await _tap(tester, 'video-subscription-menu-subscription-1');
    await _tap(tester, 'video-subscription-edit-subscription-1');
    await _tap(tester, 'video-subscription-menu-subscription-1');
    await _tap(tester, 'video-subscription-delete-subscription-1');
    expect(actions, <String>['check', 'edit', 'delete']);
    expect(tester.takeException(), isNull);
  });

  group('每集一格', () {
    VideoDownloadSubscriptionItemRow item(
      int episode, {
      String? jobId,
      String status = VideoDownloadSubscriptionItemStatus.queued,
      int season = 1,
    }) => VideoDownloadSubscriptionItemRow(
      id: season * 100 + episode,
      subscriptionId: 'subscription-1',
      logicalItemKey: 'S0${season}E$episode',
      resourceProvider: 'nyaa:default',
      selectedResourceId: 'r$episode',
      torrentHash: null,
      title: '[Group] Show - $episode',
      season: season,
      episode: episode,
      publishedAt: null,
      jobId: jobId,
      status: status,
      error: null,
      discoveredAt: 0,
      updatedAt: 0,
    );
    VideoDownloadJobRow job(String id, String lifecycle, {String? stage}) =>
        VideoDownloadJobRow(
          jobId: id,
          resourceProvider: 'nyaa:default',
          selectedResourceId: 'resource-$id',
          resourceTitle: 'release $id',
          mediaKind: 'tv',
          title: 'Show',
          backendKind: 'embedded',
          backendProfileId: 'default',
          fingerprint: 'embedded-test',
          category: 'fushi-video',
          organizationPolicy: 'library',
          subtitlePolicy: 'bestEffort',
          lifecycle: lifecycle,
          stage: stage ?? VideoDownloadJobStage.download,
          stageProgress: 0.4,
          priority: 0,
          attemptCount: 0,
          maxAttempts: 3,
          createdAt: 1,
          updatedAt: 2,
        );

    const SubscriptionSeasonFacts facts = SubscriptionSeasonFacts(
      episodeCount: 12,
      episodes: <int, SubscriptionEpisodeFact>{
        8: SubscriptionEpisodeFact(airDate: '2026-08-01'),
        9: SubscriptionEpisodeFact(airDate: '2026-08-01', inLibrary: true),
        12: SubscriptionEpisodeFact(airDate: '2026-08-20'),
      },
    );
    final List<VideoDownloadSubscriptionItemRow> items =
        <VideoDownloadSubscriptionItemRow>[
          item(3, jobId: 'done'),
          item(4, jobId: 'run'),
          item(5, jobId: 'bad'),
          item(6, status: VideoDownloadSubscriptionItemStatus.discovered),
          item(7),
        ];
    final Map<String, VideoDownloadJobRow> jobs = <String, VideoDownloadJobRow>{
      'done': job('done', VideoDownloadJobLifecycle.completed),
      'run': job('run', VideoDownloadJobLifecycle.active),
      'bad': job('bad', VideoDownloadJobLifecycle.failed),
    };

    List<SubscriptionEpisodeState> states(
      SubscriptionSeasonFacts? seasonFacts,
    ) => <SubscriptionEpisodeState>[
      for (final SubscriptionEpisodeCell cell in subscriptionEpisodeCells(
        subscription: _subscription(),
        items: items,
        jobs: jobs,
        facts: seasonFacts,
        now: DateTime(2026, 8, 10),
      ))
        cell.state,
    ];

    test('每种状态都来自记录：任务、跟踪项、刮削、订阅范围', () {
      expect(states(facts), const <SubscriptionEpisodeState>[
        SubscriptionEpisodeState.outOfRange,
        SubscriptionEpisodeState.outOfRange,
        SubscriptionEpisodeState.library,
        SubscriptionEpisodeState.downloading,
        SubscriptionEpisodeState.failed,
        SubscriptionEpisodeState.queued,
        SubscriptionEpisodeState.taskRemoved,
        SubscriptionEpisodeState.notFound,
        SubscriptionEpisodeState.library,
        SubscriptionEpisodeState.notFound,
        SubscriptionEpisodeState.notFound,
        SubscriptionEpisodeState.notAired,
      ]);
    });

    test('不知道总集数时只画到见过的最大集号', () {
      expect(states(null), hasLength(7));
      expect(states(null), isNot(contains(SubscriptionEpisodeState.notAired)));
    });

    test('筛选：有失败的集算有问题；范围内全部入库才算已完结', () {
      final VideoDownloadSubscriptionRow sub = _subscription(lastError: null);
      List<SubscriptionEpisodeCell> cells(SubscriptionSeasonFacts? f) =>
          subscriptionEpisodeCells(
            subscription: sub,
            items: items,
            jobs: jobs,
            facts: f,
            now: DateTime(2026, 8, 10),
          );
      expect(subscriptionHasProblem(sub, cells(facts)), isTrue);
      expect(subscriptionFinished(sub, cells(facts), facts), isFalse);
      const SubscriptionSeasonFacts all = SubscriptionSeasonFacts(
        episodeCount: 7,
        episodes: <int, SubscriptionEpisodeFact>{
          3: SubscriptionEpisodeFact(inLibrary: true),
          4: SubscriptionEpisodeFact(inLibrary: true),
          5: SubscriptionEpisodeFact(inLibrary: true),
          6: SubscriptionEpisodeFact(inLibrary: true),
          7: SubscriptionEpisodeFact(inLibrary: true),
        },
      );
      expect(subscriptionFinished(sub, cells(all), all), isTrue);
      expect(
        subscriptionFinished(sub, cells(all), null),
        isFalse,
        reason: '不知道总集数就不下「已完结」的结论',
      );
    });

    for (final (String name, Size size, BrowseSkin skin)
        in <(String, Size, BrowseSkin)>[
          for (final BrowseSkin skin
              in BrowseSkin.values) ...<(String, Size, BrowseSkin)>[
            ('${skin.name} 宽屏', const Size(1400, 900), skin),
            ('${skin.name} 窄屏', const Size(390, 844), skin),
          ],
        ]) {
      testWidgets('$name：格子按状态画，失败的那集就地重试，左栏能筛出它', (WidgetTester tester) async {
        final List<int> retried = <int>[];
        await _pump(
          tester,
          size: size,
          skin: skin,
          subscriptions: <VideoDownloadSubscriptionRow>[
            _subscription(lastError: null),
          ],
          items: <String, List<VideoDownloadSubscriptionItemRow>>{
            'subscription-1': items,
          },
          jobs: jobs,
          seasonFacts: const <String, SubscriptionSeasonFacts>{
            'subscription-1': facts,
          },
          onToggle: (_, __) async {},
          onCheck: (_) async {},
          onDelete: (_) async {},
          onRetryEpisode: (_, SubscriptionEpisodeCell cell) async =>
              retried.add(cell.episode),
        );
        expect(find.byType(SubscriptionEpisodeMark), findsAtLeast(12));
        expect(
          find.byKey(
            const ValueKey<String>(
              'video-subscription-cell-subscription-1-5-failed',
            ),
          ),
          findsOneWidget,
        );
        await _tap(tester, 'video-subscription-retry-subscription-1');
        expect(retried, <int>[5]);

        // Apple 的左栏是分段，段上没有逐项 key（分段本身由 browse_rail_test 覆盖）。
        if (skin == BrowseSkin.apple) return;
        await _tap(tester, 'browse-subscriptions-rail-finished');
        expect(
          find.byKey(
            const ValueKey<String>('video-subscription-card-subscription-1'),
          ),
          findsNothing,
        );
        await _tap(tester, 'browse-subscriptions-rail-problem');
        expect(
          find.byKey(
            const ValueKey<String>('video-subscription-card-subscription-1'),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('重试一集失败：提示原因，按钮重新可点', (WidgetTester tester) async {
      int attempts = 0;
      await _pump(
        tester,
        size: const Size(1400, 900),
        subscriptions: <VideoDownloadSubscriptionRow>[
          _subscription(lastError: null),
        ],
        items: <String, List<VideoDownloadSubscriptionItemRow>>{
          'subscription-1': items,
        },
        jobs: jobs,
        onToggle: (_, __) async {},
        onCheck: (_) async {},
        onDelete: (_) async {},
        onRetryEpisode: (_, __) async {
          attempts++;
          throw const VideoDownloadPipelineActionRequired('torrent lost');
        },
      );
      await _tap(tester, 'video-subscription-retry-subscription-1');
      expect(
        find.text(t.download_task_action_failed(error: 'torrent lost')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await _tap(tester, 'video-subscription-retry-subscription-1');
      expect(attempts, 2);
      expect(tester.takeException(), isNull);
    });

    test('失败说明：没有下载管线 / 订阅已停用各有专门文案，其余带原因', () {
      Object? thrown;
      try {
        requireDownloadPipeline<Object>(null);
      } on Object catch (error) {
        thrown = error;
      }
      expect(
        downloadActionFailureMessage(thrown!),
        t.download_backend_not_configured,
      );
      expect('$thrown', t.download_backend_not_configured);
      String rejected(String reason) => downloadActionFailureMessage(
        HostSubscriptionRejected(409, reason, 'raw $reason'),
      );
      expect(rejected('unsupported'), t.download_backend_not_configured);
      expect(
        rejected('disabled'),
        t.download_subscription_disabled_enable_first,
      );
      expect(rejected('other'), 'raw other');
      expect(
        downloadActionFailureMessage(Exception('x')),
        t.download_task_action_failed(error: '${Exception('x')}'),
      );
    });

    testWidgets('没有订阅时给一条去发现的路', (WidgetTester tester) async {
      int opened = 0;
      await _pump(
        tester,
        subscriptions: const <VideoDownloadSubscriptionRow>[],
        onToggle: (_, __) async {},
        onCheck: (_) async {},
        onDelete: (_) async {},
        onOpenDiscover: () => opened++,
      );
      await _tap(tester, 'video-subscription-empty-discover');
      expect(opened, 1);
    });
  });

  // B3 订阅管理重做（2026-08-21）：搜索/排序、编辑入口、逐集视图、legacy 显式。
  test('B3：摘要函数支持 List 值（torznab 多值规则不再漏显）', () {
    expect(
      videoDownloadSubscriptionFilterSummary(
        '{"strict":true,"language":["Japanese","Chinese"],"codec":"HEVC"}',
      ),
      containsAll(<String>['Japanese', 'Chinese', 'HEVC']),
    );
  });

  test('B3：搜索与排序纯函数', () {
    VideoDownloadSubscriptionRow row(
      String id,
      String title, {
      int createdAt = 0,
      int? lastMatchedAt,
    }) => VideoDownloadSubscriptionRow(
      subscriptionId: id,
      resourceProvider: 'nyaa:default',
      metadataProvider: 'anilist',
      externalId: id,
      mediaKind: 'tv',
      discoveryCategory: 'anime',
      title: title,
      year: null,
      season: null,
      coverUrl: null,
      searchQuery: 'query-$id',
      filterJson: '{}',
      mode: 'ongoing',
      startAfterEpisode: null,
      backendKind: 'embedded',
      backendProfileId: null,
      fingerprint: 'f',
      category: 'c',
      targetSourceId: null,
      collectionId: null,
      organizationPolicy: 'library',
      subtitlePolicy: 'none',
      enabled: true,
      nextCheckAt: null,
      claimedBy: null,
      claimExpiresAt: null,
      retryCount: 0,
      lastCheckedAt: null,
      lastMatchedAt: lastMatchedAt,
      fulfilledAt: null,
      lastError: null,
      createdAt: createdAt,
      updatedAt: 0,
    );

    final List<VideoDownloadSubscriptionRow> rows =
        <VideoDownloadSubscriptionRow>[
          row('a', 'Beta Show', createdAt: 10),
          row('b', 'Alpha Show', createdAt: 20, lastMatchedAt: 5),
        ];
    expect(
      filterVideoDownloadSubscriptions(<VideoDownloadSubscriptionRow>[
        row('c', 'Ｆａｔｅ Show'),
      ], 'fate'),
      hasLength(1),
      reason: '全角标题归一化后可被半角查询命中',
    );
    expect(
      filterVideoDownloadSubscriptions(rows, 'alpha').single.subscriptionId,
      'b',
    );
    expect(
      sortedVideoDownloadSubscriptions(
        rows,
        VideoDownloadSubscriptionSort.titleAsc,
      ).first.subscriptionId,
      'b',
    );
    expect(
      sortedVideoDownloadSubscriptions(
        rows,
        VideoDownloadSubscriptionSort.lastMatchedDesc,
      ).first.subscriptionId,
      'b',
      reason: '有命中时间的排在没有的前面',
    );
    expect(
      sortedVideoDownloadSubscriptions(
        rows,
        VideoDownloadSubscriptionSort.createdDesc,
      ).first.subscriptionId,
      'b',
    );
  });

  testWidgets('B3：编辑入口回调、逐集视图展开、写坏的整理策略给本地化原因', (WidgetTester tester) async {
    final List<String> actions = <String>[];
    final VideoDownloadSubscriptionRow normal = _subscription();
    final VideoDownloadSubscriptionRow legacy = VideoDownloadSubscriptionRow(
      subscriptionId: 'legacy-1',
      resourceProvider: 'nyaa:default',
      metadataProvider: 'anilist',
      externalId: '200',
      mediaKind: 'tv',
      discoveryCategory: 'anime',
      title: 'Legacy imported show',
      year: null,
      season: null,
      coverUrl: null,
      searchQuery: 'legacy',
      filterJson: '{}',
      mode: 'ongoing',
      startAfterEpisode: null,
      backendKind: 'legacy',
      backendProfileId: null,
      fingerprint: 'legacy',
      category: 'c',
      targetSourceId: null,
      collectionId: null,
      organizationPolicy: 'legacy',
      subtitlePolicy: 'none',
      enabled: true,
      nextCheckAt: null,
      claimedBy: null,
      claimExpiresAt: null,
      retryCount: 0,
      lastCheckedAt: null,
      lastMatchedAt: null,
      fulfilledAt: null,
      lastError:
          VideoDownloadSubscriptionConfigIssue.legacyOrganization.message,
      createdAt: 0,
      updatedAt: 0,
    );
    final VideoDownloadSubscriptionItemRow item =
        VideoDownloadSubscriptionItemRow(
          id: 1,
          subscriptionId: normal.subscriptionId,
          logicalItemKey: 'S01E05',
          resourceProvider: 'nyaa:default',
          selectedResourceId: 'r1',
          torrentHash: null,
          title: '[Group] Show - 05 (1080p)',
          season: 1,
          episode: 5,
          publishedAt: null,
          jobId: null,
          status: VideoDownloadSubscriptionItemStatus.processed,
          error: null,
          discoveredAt: 0,
          updatedAt: 0,
        );

    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      TranslationProvider(
        child: withShortcutScope(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: Scaffold(
              body: VideoDownloadSubscriptionsView(
                subscriptions: <VideoDownloadSubscriptionRow>[normal, legacy],
                checkingAll: false,
                onCheckAll: () async {},
                onToggle: (_, __) async {},
                onCheck: (_) async {},
                onDelete: (_) async {},
                onEdit: (VideoDownloadSubscriptionRow row) async =>
                    actions.add('edit:${row.subscriptionId}'),
                items: <String, List<VideoDownloadSubscriptionItemRow>>{
                  normal.subscriptionId: <VideoDownloadSubscriptionItemRow>[
                    item,
                  ],
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 旧版订阅已由宿主步骤 n1/legacy_plans_final 全部并入 library 形态，不再有专门的
    // legacy 展示；还报 legacyOrganization 的行按「写坏了」给本地化原因，不摆英文原文。
    expect(find.text(t.download_subscription_error_corrupted), findsOneWidget);
    expect(
      find.textContaining('Legacy organization subscriptions'),
      findsNothing,
    );

    // 逐集视图展开；窄屏的编辑也在展开区。
    await _tap(tester, 'video-subscription-expand-subscription-1');
    await _tap(tester, 'video-subscription-edit-inline-subscription-1');
    expect(actions, <String>['edit:subscription-1']);
    expect(
      find.byKey(const ValueKey<String>('video-subscription-item-1')),
      findsOneWidget,
    );
    expect(find.textContaining('S01E05'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('B3：搜索框过滤订阅卡片', (WidgetTester tester) async {
    await _pump(
      tester,
      size: const Size(700, 900),
      subscriptions: <VideoDownloadSubscriptionRow>[_subscription()],
      onToggle: (_, __) async {},
      onCheck: (_) async {},
      onDelete: (_) async {},
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('video-subscription-search')),
      'zzz-no-match',
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(
        const ValueKey<String>('video-subscription-card-subscription-1'),
      ),
      findsNothing,
    );
    expect(find.text(t.subscription_no_match), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
