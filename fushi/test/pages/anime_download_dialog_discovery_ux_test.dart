import 'dart:convert';
import 'dart:async';

import 'package:fushi_engine/media/video/subtitle/video_subtitle_policy.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/media/torrent/bt_site_config.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/nyaa_client.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        FushiDatabase,
        MediaSourceRow,
        VideoDownloadSubtitlePin,
        VideoSubtitlePinProvider;
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart'
    show VideoDownloadSubscriptionService;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart'
    show FushiOutlinedButton;
import 'package:fushi/src/media/video/anilist_client.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi_engine/media/video/jimaku_client.dart';
import 'package:fushi/src/pages/implementations/anime_download_dialog.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/pages/implementations/jimaku_entry_picker.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/models/preferences_repository.dart';

import '../helpers/test_platform_services.dart';
import '../torrent/nyaa_html_fixture.dart';
import '../helpers/glass_unwrap.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/pump_real_until.dart';
import '../helpers/real_until.dart';
import '../support/fake_qb_connection_config_pref.dart';

/// 番剧下载「发现」流 UX 回归：
/// - Nyaa 搜索网络故障不再吞成「无结果」/统一文案：错误态展示真实异常串 +
///   代理提示 + 「去设置」（用户报告：站点被墙时切分类超时无从定位）。
/// - 选种结果排序（做种数/体积/发布时间，一律降序）。
/// - 手动字幕搜索词默认罗马字（与 Nyaa 查询词同口径），下拉可切日文原名。
/// - 集号输入框宽度必须放得下 label（BUG-1184：先后写死 72、96，都是在同一个错误
///   里换更大的数字；label 随语言/字号/界面缩放变长，写死多少都会被裁）。

const AniListMedia _kMedia = AniListMedia(
  id: 1,
  romaji: 'Test Anime',
  native: 'テスト・アニメ',
  english: 'The Test Anime',
  episodes: 12,
  seasonYear: 2026,
);

const NyaaTorrent _kTorrent = NyaaTorrent(
  title: '[Group] Test Anime - 01 [1080p]',
  torrentUrl: 'https://nyaa.si/download/1.torrent',
  pageUrl: 'https://nyaa.si/view/1',
  infoHash: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  seeders: 100,
  leechers: 1,
  downloads: 1000,
  sizeText: '1.4 GiB',
  sizeBytes: 1503238553,
  categoryId: '1_2',
  trusted: false,
  remake: false,
  pubDate: null,
);

/// 三条做种数 / 体积交错的结果（排序用例）。
final String _kSortHtml = nyaaSearchHtml(<NyaaHtmlRow>[
  NyaaHtmlRow(
    title: 'seeders-top',
    infoHash: 'a' * 40,
    seeders: 300,
    size: '1 GiB',
  ),
  NyaaHtmlRow(
    title: 'size-top',
    infoHash: 'b' * 40,
    seeders: 10,
    size: '10 GiB',
  ),
  NyaaHtmlRow(title: 'middle', infoHash: 'c' * 40, seeders: 100, size: '5 GiB'),
]);

/// 记下交给下载管线的入队请求（选种推送的唯一出口）；其余方法本文件用不到。
class _RecordingPipeline implements VideoDownloadPipelineService {
  final List<VideoDownloadEnqueueRequest> enqueued =
      <VideoDownloadEnqueueRequest>[];

  @override
  Future<String> enqueue(VideoDownloadEnqueueRequest request) async {
    enqueued.add(request);
    return 'job-${enqueued.length}';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const MediaSourceRow _kVideoSource = MediaSourceRow(
  videoGroupingMode: 'series',
  lastScanId: 0,
  isPrivate: false,
  autoScan: false,
  id: 1,
  label: 'videos',
  mediaKind: 'video',
  transport: 'local',
  rootPath: r'D:\media',
  mediaCount: 0,
  recursive: true,
  sortOrder: 0,
  createdAt: 1,
);

const VideoDownloadBackendTarget _kTarget = VideoDownloadBackendTarget(
  identity: VideoDownloadBackendIdentity(
    kind: 'qbittorrent',
    profileId: 'qb',
    fingerprint: 'test',
  ),
  category: 'fushi-video',
);

class _FakeAppModel extends AppModel {
  _FakeAppModel(this._httpHandler) : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  final Future<http.Response> Function(http.Request request) _httpHandler;
  final _RecordingPipeline pipeline = _RecordingPipeline();

  /// 非 null：订阅服务在场（只用到「在不在」）。
  VideoDownloadSubscriptionService? subscriptions;

  @override
  DownloadCenterHost createDownloadCenter() => _FakeDownloadCenter(this);

  @override
  Future<http.Client> createDownloadHttpClient() async =>
      MockClient(_httpHandler);

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _FakeAppModelPrefs
            ? prefsRepo
            : _FakeAppModelPrefs(prefsRepo),
      );
}

/// [_FakeAppModel] 的下载中心：管线 / 默认来源 / 落点 / 订阅服务都是替身。
class _FakeDownloadCenter extends DownloadCenterHost {
  _FakeDownloadCenter(this._owner) : super(_owner);

  final _FakeAppModel _owner;

  @override
  VideoDownloadPipelineService? get videoDownloadPipelineService =>
      _owner.pipeline;

  @override
  Future<MediaSourceRow?> defaultVideoDownloadSource() async => _kVideoSource;

  @override
  Future<VideoDownloadBackendTarget>
  currentVideoDownloadBackendTarget() async => _kTarget;

  @override
  VideoDownloadSubscriptionService? get videoDownloadSubscriptionService =>
      _owner.subscriptions;
}

/// [_FakeAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _FakeAppModelPrefs extends PreferencesRepository
    with FakeQbConnectionConfigPref {
  _FakeAppModelPrefs(super.base) : super.sharing();

  // Fushi 不内置 BT 站：番剧选种走用户添加的 Nyaa 式站点。
  @override
  dynamic getPref(String key, {dynamic defaultValue}) =>
      key == kResourceBtSitesPref
      ? encodeBtSiteConfigs(<BtSiteConfig>[
          BtSiteConfig(
            id: 'test-anime-site',
            baseUrl: Uri.parse('https://nyaa.si'),
            format: BtSiteFormat.nyaa,
            domains: const <BtSiteDomain>{BtSiteDomain.anime},
            nyaaCategories: const <BtSiteDomain, String>{
              BtSiteDomain.anime: '1_0',
            },
          ),
        ])
      : super.getPref(key, defaultValue: defaultValue);

  @override
  String get jimakuApiKey => 'key';

  @override
  QbConnectionConfig? get fakeQbConnectionConfig => const QbConnectionConfig(
    backend: QbConnectionConfig.backendQbittorrent,
    baseUrl: 'http://127.0.0.1:1',
  );

  @override
  bool get torrentUploadIntroShown => true;

  // BT 前的 P2P 说明不在这些用例的范围里。
  @override
  bool get p2pDownloadNoticeDismissed => true;
}

/// 订阅服务在场（只用到「在不在」；建订阅本身经库，见用例）。
class _PresentSubscriptionService implements VideoDownloadSubscriptionService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 订阅服务在场、但库不可用：建订阅一定失败（任务已入队之后）。
class _SubscribingAppModel extends _FakeAppModel {
  _SubscribingAppModel(super.httpHandler) {
    subscriptions = _PresentSubscriptionService();
  }

  // 订阅写库这一步失败（入队已成功之后）。
  @override
  FushiDatabase get database => throw Exception('library unavailable');
}

/// 用户还没添加任何 BT 站。
class _NoBtSiteAppModel extends _FakeAppModel {
  _NoBtSiteAppModel(super.httpHandler);

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _NoBtSiteAppModelPrefs
            ? prefsRepo
            : _NoBtSiteAppModelPrefs(prefsRepo),
      );
}

/// [_NoBtSiteAppModel] 在 [_FakeAppModelPrefs] 之上再覆写的成员。
class _NoBtSiteAppModelPrefs extends _FakeAppModelPrefs {
  _NoBtSiteAppModelPrefs(super.base);

  @override
  dynamic getPref(String key, {dynamic defaultValue}) =>
      key == kResourceBtSitesPref
      ? encodeBtSiteConfigs(const <BtSiteConfig>[])
      : super.getPref(key, defaultValue: defaultValue);
}

void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  Future<void> pumpDialog(
    WidgetTester tester,
    _FakeAppModel appModel, {
    NyaaTorrent? torrent,
  }) async {
    await ensureMemoryPrefs(appModel, tester: tester);
    final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
        child: TranslationProvider(
          child: MaterialApp(
            navigatorKey: navigator,
            home: const Scaffold(body: SizedBox.shrink()),
          ),
        ),
      ),
    );
    // 选种页压在一条路由上（生产经弹层打开）：推送成功后它会 pop 自己。
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (BuildContext context) => Scaffold(
            body: AnimeDownloadDialog(
              sheet: true,
              debugInitialMedia: _kMedia,
              debugInitialTorrent: torrent,
              // 节流按真实时钟记在静态表里，连跑多条搜索用例会越排越远。
              debugNyaaMinRequestInterval: Duration.zero,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('纯函数', () {
    test('compareNyaaTorrents：三键降序，size/date 缺失沉底', () {
      final NyaaTorrent small = _torrentWith(seeders: 5, sizeBytes: 100);
      final NyaaTorrent big = _torrentWith(seeders: 1, sizeBytes: 900);
      final NyaaTorrent noSize = _torrentWith(seeders: 9, sizeBytes: null);
      expect(
        compareNyaaTorrents(TorrentSortKey.seeders, noSize, small) < 0,
        true,
      );
      expect(compareNyaaTorrents(TorrentSortKey.size, big, small) < 0, true);
      expect(compareNyaaTorrents(TorrentSortKey.size, small, noSize) < 0, true);

      final NyaaTorrent newer = _torrentWith(
        seeders: 1,
        pubDate: DateTime.utc(2026, 7, 2),
      );
      final NyaaTorrent older = _torrentWith(
        seeders: 1,
        pubDate: DateTime.utc(2026, 7, 1),
      );
      final NyaaTorrent noDate = _torrentWith(seeders: 1);
      expect(compareNyaaTorrents(TorrentSortKey.date, newer, older) < 0, true);
      expect(compareNyaaTorrents(TorrentSortKey.date, older, noDate) < 0, true);
    });

    test('animeTitleOptions：罗马字优先、去空去重保序', () {
      expect(animeTitleOptions(_kMedia), <String>[
        'Test Anime',
        'テスト・アニメ',
        'The Test Anime',
      ]);
      expect(
        animeTitleOptions(
          const AniListMedia(id: 2, romaji: 'Same', native: 'Same'),
        ),
        <String>['Same'],
      );
      expect(
        animeTitleOptions(const AniListMedia(id: 3, native: 'ネイティブ')),
        <String>['ネイティブ'],
      );
    });
  });

  testWidgets('没有 BT 站：不发请求，结果区引导去添加 BT 站', (WidgetTester tester) async {
    int requests = 0;
    final _FakeAppModel appModel = _NoBtSiteAppModel((http.Request req) async {
      requests++;
      return http.Response(kNyaaNoResultsHtml, 200);
    });
    await pumpDialog(tester, appModel);
    await tester.tap(find.byTooltip(t.anime_download_search).first);
    await tester.pumpAndSettle();

    expect(requests, 0, reason: 'Fushi 不内置任何 BT 站，没有站点就不发请求');
    expect(
      find.byKey(const ValueKey<String>('anime-download-bt-site-missing')),
      findsOneWidget,
    );
    expect(find.text(t.bt_site_missing_status), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('anime-download-open-bt-sites')),
      findsOneWidget,
    );
    expect(find.text(t.anime_download_no_results), findsNothing);
  });

  testWidgets('Nyaa 搜索网络错误：展示真实异常串 + 代理提示 + 去设置', (WidgetTester tester) async {
    final _FakeAppModel appModel = _FakeAppModel((http.Request req) async {
      throw http.ClientException('HandshakeException: 站点被墙', req.url);
    });
    await pumpDialog(tester, appModel);

    // Nyaa 查询词已预填罗马字，直接点搜索。
    await tester.tap(find.byTooltip(t.anime_download_search).first);
    await tester.pumpAndSettle();

    expect(find.text(t.anime_download_search_failed), findsOneWidget);
    expect(find.textContaining('HandshakeException'), findsOneWidget);
    expect(find.text(t.anime_download_search_error_proxy_hint), findsOneWidget);
    expect(find.text(t.download_open_settings), findsOneWidget);
  });

  testWidgets('Nyaa 真 0 条：展示实际查询词与筛选；损坏 feed 不伪装成无结果', (
    WidgetTester tester,
  ) async {
    final _FakeAppModel emptyModel = _FakeAppModel(
      (http.Request req) async => http.Response(kNyaaNoResultsHtml, 200),
    );
    await pumpDialog(tester, emptyModel);
    await tester.tap(find.byTooltip(t.anime_download_search).first);
    await tester.pumpAndSettle();

    expect(find.text(t.anime_download_no_results), findsOneWidget);
    expect(find.textContaining('Query: Test Anime;'), findsOneWidget);
    expect(
      find.textContaining(
        'filters: ${t.anime_download_category_all} · '
        '${t.anime_download_unfiltered}',
      ),
      findsOneWidget,
    );

    // 不是搜索页的响应必须落错误态并带真实解析原因，不能再显示「无结果」。
    await tester.pumpWidget(const SizedBox.shrink());
    final _FakeAppModel brokenModel = _FakeAppModel(
      (http.Request req) async => http.Response('not xml <<<', 200),
    );
    await pumpDialog(tester, brokenModel);
    await tester.tap(find.byTooltip(t.anime_download_search).first);
    await tester.pumpAndSettle();
    expect(find.text(t.anime_download_search_failed), findsOneWidget);
    expect(find.textContaining('missingStructure'), findsOneWidget);
    expect(find.text(t.anime_download_no_results), findsNothing);
  });

  testWidgets('Nyaa 请求 generation + snapshot：旧请求晚回不覆盖，0条文案不读未提交控件', (
    WidgetTester tester,
  ) async {
    final Completer<http.Response> oldResponse = Completer<http.Response>();
    final _FakeAppModel appModel = _FakeAppModel((http.Request req) async {
      if (req.url.queryParameters['q'] == 'old query') {
        return oldResponse.future;
      }
      return http.Response(kNyaaNoResultsHtml, 200);
    });
    await pumpDialog(tester, appModel);

    final Finder queryField = find.byWidgetPredicate(
      (Widget widget) =>
          widget is TextField &&
          widget.decoration?.labelText == t.anime_download_nyaa_query,
    );
    final Finder searchButton = find.descendant(
      of: queryField,
      matching: find.byTooltip(t.anime_download_search),
    );
    await tester.enterText(queryField, 'old query');
    await tester.tap(searchButton);
    await tester.pump();

    await tester.enterText(queryField, 'new query');
    await tester.tap(searchButton);
    await tester.pumpAndSettle();
    expect(find.text(t.anime_download_no_results), findsOneWidget);
    expect(find.textContaining('Query: new query;'), findsOneWidget);

    // 控件改了但没发请求：0 条说明仍必须绑定上一响应的 snapshot。
    await tester.enterText(queryField, 'unsent current text');
    await tester.pump();
    expect(find.textContaining('Query: new query;'), findsOneWidget);
    expect(find.textContaining('Query: unsent current text;'), findsNothing);

    oldResponse.complete(http.Response(_kSortHtml, 200));
    await tester.pumpAndSettle();
    expect(find.text(t.anime_download_no_results), findsOneWidget);
    expect(
      find.text('seeders-top'),
      findsNothing,
      reason: '旧 generation 晚回不得覆盖新请求的有效 empty 结果',
    );
  });

  testWidgets('选种结果排序：默认做种数降序，切「体积」就地重排', (WidgetTester tester) async {
    final _FakeAppModel appModel = _FakeAppModel((http.Request req) async {
      return http.Response.bytes(_kSortHtml.codeUnits, 200);
    });
    await pumpDialog(tester, appModel);

    await tester.tap(find.byTooltip(t.anime_download_search).first);
    await tester.pumpAndSettle();

    // 只收结果行（结果行是分段卡里的 FushiListItem，按已知标题过滤）。
    const Set<String> known = <String>{'seeders-top', 'middle', 'size-top'};
    List<String> titles() => tester
        .widgetList<FushiListItem>(find.byType(FushiListItem))
        .map((FushiListItem tile) => tile.title)
        .whereType<Text>()
        .map((Text text) => text.data)
        .whereType<String>()
        .where(known.contains)
        .toList();
    expect(titles(), <String>['seeders-top', 'middle', 'size-top']);

    // 打开排序菜单，切换到「体积」。
    await tester.tap(
      find.text('${t.sort_by}: ${t.anime_download_sort_seeders}'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.anime_download_sort_size).last);
    await tester.pumpAndSettle();

    expect(titles(), <String>['size-top', 'middle', 'seeders-top']);
    expect(
      find.text('${t.sort_by}: ${t.anime_download_sort_size}'),
      findsOneWidget,
    );
  });

  testWidgets('确认阶段：字幕搜索词默认罗马字、下拉可切日文原名、集号框放得下 label', (
    WidgetTester tester,
  ) async {
    final _FakeAppModel appModel = _FakeAppModel(
      (http.Request req) async => http.Response('', 404),
    );
    await pumpDialog(tester, appModel, torrent: _kTorrent);

    final Finder queryField = find.byWidgetPredicate(
      (Widget w) =>
          w is TextField && w.decoration?.labelText == t.video_jimaku_query,
    );
    expect(queryField, findsOneWidget);
    expect(
      tester
          .widget<TextField>(glassUnwrap<TextField>(queryField))
          .controller!
          .text,
      'Test Anime',
    );

    // 标题候选下拉：切到日文原名。
    await tester.tap(find.byIcon(FushiIcons.dropDown).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('テスト・アニメ').last);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(glassUnwrap<TextField>(queryField))
          .controller!
          .text,
      'テスト・アニメ',
    );

    // BUG-1184：集号框宽度必须放得下 label，且**由 label 的实测宽度决定**。
    //
    // 这里原先断言的是「宽度恰好 96」——而 96 本身就是上一次补丁的产物（更早写死
    // 72，注释写着「72 在界面缩放 >1 时 label 截成『集…』」）。同一个错误换个更大
    // 的数字，label 一变长（中文「集数（可选）」、英文 `Episode (optional)`）照样
    // 被裁，用户在 1920 宽的窗口上截到了「集数···」——跟屏幕宽窄根本无关。
    // 现在断言的是「装得下」这个性质，而不是某个具体数字。
    final Finder episodeField = find.byWidgetPredicate(
      (Widget w) =>
          w is TextField && w.decoration?.labelText == t.video_jimaku_episode,
    );
    expect(episodeField, findsOneWidget);

    final TextPainter labelPainter = TextPainter(
      text: TextSpan(
        text: t.video_jimaku_episode,
        style: Theme.of(tester.element(episodeField)).textTheme.bodyLarge,
      ),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(tester.element(episodeField)),
      maxLines: 1,
    )..layout();
    final double labelWidth = labelPainter.width;
    labelPainter.dispose();

    final double fieldWidth = tester.getSize(episodeField).width;
    expect(
      fieldWidth,
      greaterThan(96.0),
      reason:
          '不得退回写死的 96（更早是 72）——label 随语言/字号/界面缩放变长，'
          '写死多少都会被裁（BUG-1184）',
    );
    expect(
      fieldWidth,
      greaterThanOrEqualTo(labelWidth),
      reason: '框宽必须由 label 的实测宽度决定，至少放得下 label 本体',
    );
    // 注：本用例跑在对话框真实布局里，拿不到那一行的可用宽度，而宽度上限是行宽的
    // 四成；加之测试字体（Ahem）每字符整字宽、把 label 量成真实字体的两倍多，所以
    // 这里只能断言到「不是常数、装得下 label 本体」。「含内边距完整装下」这条性质
    // 由 test/widgets/narrow_screen_overflow_test.dart 覆盖——那里可以自己给定行宽。
  });

  // BUG-1190：下拉换标题只改输入框文本、不重搜，用户看到的是「番剧名换了、
  // 底下的字幕来源纹丝不动」，会当成功能坏了。选中即搜。
  testWidgets('确认阶段：下拉切标题立即重搜 Jimaku 并刷新字幕来源', (WidgetTester tester) async {
    int searchCalls = 0;
    final _FakeAppModel appModel = _FakeAppModel((http.Request req) async {
      final String url = req.url.toString();
      if (url.contains('/entries/search')) {
        searchCalls++;
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<Map<String, Object>>[
              <String, Object>{'id': 7, 'name': 'テスト・アニメ 字幕'},
            ]),
          ),
          200,
        );
      }
      if (url.contains('/files')) {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<Map<String, Object>>[
              <String, Object>{
                'name': 'Test Anime - 01.ja.srt',
                'url': 'https://jimaku.cc/f/1.srt',
              },
            ]),
          ),
          200,
        );
      }
      return http.Response('', 404);
    });
    await pumpDialog(tester, appModel, torrent: _kTorrent);
    // debug 直达确认阶段不自动联网搜；此时还没有任何字幕来源。
    expect(searchCalls, 0);
    expect(find.text(t.anime_download_no_subs), findsOneWidget);

    await tester.tap(find.byIcon(FushiIcons.dropDown).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('テスト・アニメ').last);
    await tester.pumpAndSettle();

    expect(searchCalls, 1, reason: '选中标题即触发重搜，不必再点放大镜');
    // 字幕来源 chip 换成新搜到的条目，字幕列表给出该单集种子对应的第 1 集。
    expect(find.text('テスト・アニメ 字幕'), findsOneWidget);
    expect(find.text('Test Anime - 01.ja.srt'), findsOneWidget);
    expect(find.text(t.anime_download_no_subs), findsNothing);
  });

  // 用户手选过字幕来源 = 他不认可自动选的首条。换番剧名重搜不得把手选静默冲掉。
  testWidgets('确认阶段：换番剧名重搜后仍保留用户手选的字幕来源条目', (WidgetTester tester) async {
    final List<int> filesForEntry = <int>[];
    final _FakeAppModel appModel = _FakeAppModel((http.Request req) async {
      final String url = req.url.toString();
      if (url.contains('/entries/search')) {
        // 两次搜索都返回同样的两个条目（重搜后手选那条依然存在）。
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<Map<String, Object>>[
              <String, Object>{'id': 11, 'name': 'Auto First Entry'},
              <String, Object>{'id': 22, 'name': 'User Picked Entry'},
            ]),
          ),
          200,
        );
      }
      final RegExpMatch? files = RegExp(
        r'/entries/(\d+)/files',
      ).firstMatch(url);
      if (files != null) {
        filesForEntry.add(int.parse(files.group(1)!));
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<Map<String, Object>>[
              <String, Object>{
                'name': 'Test Anime - 01.ja.srt',
                'url': 'https://jimaku.cc/f/1.srt',
              },
            ]),
          ),
          200,
        );
      }
      return http.Response('', 404);
    });
    await pumpDialog(tester, appModel, torrent: _kTorrent);

    // 判据锚点更新（原契约不变）：条目选择器早已不是 `ChoiceChip` —— `384ccc09f`
    // 把它统一到共享 `FushiCard`（单选圆点 + 主色描边），文件里仅剩的 `ChoiceChip`
    // 是下面的语言选择器，所以按 chip label 取条目必然 `Bad state: No element`。
    // 要守的契约还是那一条「谁被选中」，换成读用户真正看到的那张卡的 `selected`
    // （与 `JimakuEntryPicker.selectedEntryId` 同源，且比读 model 更贴近渲染）。
    bool selected(String name) {
      final JimakuEntryPicker picker = tester.widget<JimakuEntryPicker>(
        find.byType(JimakuEntryPicker),
      );
      final JimakuEntry entry = picker.entries.singleWhere(
        (JimakuEntry e) => e.name == name,
      );
      return tester
          .widget<FushiCard>(
            find.byKey(ValueKey<String>('jimaku_entry_${entry.id}')),
          )
          .selected;
    }

    // 首搜：自动选中首条。
    await tester.tap(find.byTooltip(t.anime_download_search).last);
    await tester.pumpAndSettle();
    expect(selected('Auto First Entry'), isTrue);
    expect(filesForEntry, <int>[11]);

    // 用户手选第二条。
    await tester.tap(find.text('User Picked Entry'));
    await tester.pumpAndSettle();
    expect(selected('User Picked Entry'), isTrue);
    expect(filesForEntry, <int>[11, 22]);

    // 换番剧名 → 触发重搜。手选那条仍在新结果里，必须继续选中它。
    await tester.tap(find.byIcon(FushiIcons.dropDown).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('テスト・アニメ').last);
    await tester.pumpAndSettle();

    expect(selected('User Picked Entry'), isTrue, reason: '重搜不得把用户手选的条目冲回首条');
    expect(selected('Auto First Entry'), isFalse);
    // 拉的必须是手选条目的文件，不是首条的。
    expect(filesForEntry, <int>[11, 22, 22]);
  });

  // 整季包的字幕集号来自 Jimaku 侧、未与包内视频核对，可能配上错季字幕
  // （S2 包视频 01-12 遇上按绝对集号编号的条目 13-24）。不得显示成确定态。
  testWidgets('确认阶段：整季包字幕标为「集号未核对」，徽标带 ~', (WidgetTester tester) async {
    const NyaaTorrent seasonPack = NyaaTorrent(
      title: '[Grp] Test Anime S1 [BDRip 1080p x265]',
      torrentUrl: '',
      pageUrl: '',
      infoHash: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
      seeders: 10,
      leechers: 0,
      downloads: 0,
      sizeText: '10 GiB',
      sizeBytes: null,
      categoryId: '1_2',
      trusted: false,
      remake: false,
      pubDate: null,
    );
    final _FakeAppModel appModel = _FakeAppModel((http.Request req) async {
      final String url = req.url.toString();
      if (url.contains('/entries/search')) {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<Map<String, Object>>[
              <String, Object>{'id': 7, 'name': 'Season Entry'},
            ]),
          ),
          200,
        );
      }
      if (url.contains('/files')) {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<Map<String, Object>>[
              for (int ep = 1; ep <= 3; ep++)
                <String, Object>{
                  'name': 'Test Anime - 0$ep.ja.srt',
                  'url': 'https://jimaku.cc/f/$ep.srt',
                },
            ]),
          ),
          200,
        );
      }
      return http.Response('', 404);
    });
    await pumpDialog(tester, appModel, torrent: seasonPack);
    await tester.tap(find.byTooltip(t.anime_download_search).last);
    await tester.pumpAndSettle();

    expect(find.text('Test Anime - 01.ja.srt'), findsOneWidget);
    expect(
      find.text(t.anime_download_subs_episodes_unverified),
      findsOneWidget,
      reason: '整季包集号未核对，必须明说，不能画成「字幕已配好」',
    );
  });

  // BUG-1206：推送这一刻手上只有 Nyaa 标题，包里到底有哪些文件还不知道，照标题
  // 猜集号会静默配错季。所以字幕**不在推送时下载**：选种交给下载管线、字幕策略
  // best-effort，管线的字幕阶段按包内真实文件名逐集反查。
  testWidgets('BUG-1206 推送：不预下字幕，按 best-effort 交给下载管线并说明时序', (
    WidgetTester tester,
  ) async {
    final List<String> requested = <String>[];
    final _FakeAppModel appModel = _FakeAppModel((http.Request req) async {
      final String url = req.url.toString();
      requested.add(url);
      if (url.contains('/entries/search')) {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<Map<String, Object>>[
              <String, Object>{'id': 7, 'name': 'Range Entry'},
            ]),
          ),
          200,
        );
      }
      if (url.contains('/files')) {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<Map<String, Object>>[
              for (int ep = 1; ep <= 3; ep++)
                <String, Object>{
                  'name': 'Test Anime - 0$ep.ja.srt',
                  'url': 'https://jimaku.cc/f/$ep.srt',
                },
            ]),
          ),
          200,
        );
      }
      if (url.contains('/f/')) return http.Response('sub body', 200);
      return http.Response('', 404);
    });
    // 区间包（01-03）：三集各取 1 条。
    const NyaaTorrent rangePack = NyaaTorrent(
      title: '[Grp] Test Anime 01-03 [1080p]',
      torrentUrl: '',
      pageUrl: '',
      infoHash: 'cccccccccccccccccccccccccccccccccccccccc',
      seeders: 10,
      leechers: 0,
      downloads: 0,
      sizeText: '3 GiB',
      sizeBytes: null,
      categoryId: '1_2',
      trusted: false,
      remake: false,
      pubDate: null,
    );
    await pumpDialog(tester, appModel, torrent: rangePack);
    await tester.tap(find.byTooltip(t.anime_download_search).last);
    await tester.pumpAndSettle();
    expect(find.text('Test Anime - 02.ja.srt'), findsOneWidget);

    // 推送期间按钮是无限旋转的进度指示器，pumpAndSettle 永远等不到静止。
    await tester.runAsync(() async {
      await tester.tap(find.text(t.anime_download_push));
      await untilRealAsync(
        () async {
          await tester.pump();
          return find.byType(SnackBar).evaluate().isNotEmpty;
        },
        what: 'push result SnackBar shown',
        interval: const Duration(milliseconds: 10),
      );
    });
    // 推送成功后选种页关闭（路由退场动画走完），提示留在下面那页的 snack 里。
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(AnimeDownloadDialog), findsNothing);

    // ① 推送期间一条字幕都没下——这是「配对推迟到 add 之后」的直接证据。
    expect(
      requested.where((String u) => u.contains('/f/')),
      isEmpty,
      reason: '推送时不得再预下字幕：那时还不知道包里有哪些文件',
    );
    // ② 交给管线的是**意图**（这颗种子 + 这部番 + 字幕尽力配），不是结论。
    final VideoDownloadEnqueueRequest request =
        appModel.pipeline.enqueued.single;
    expect(request.resource.title, rangePack.title);
    expect(request.resource.infoHash, rangePack.infoHash);
    expect(request.media.providerId, 'anilist');
    expect(request.media.mediaId, '${_kMedia.id}');
    expect(request.subtitlePolicy, VideoDownloadSubtitlePolicy.bestEffort);
    expect(request.targetSourceId, _kVideoSource.id);
    expect(request.backendTarget, same(_kTarget));
    // 用户手动重搜过字幕（自动搜不到 / 选错时的入口）：搜到的条目就是他要的，随任务
    // 钉进管线，否则管线按作品身份照样搜不到（design-b3-n1-jimaku-pin）。
    expect(request.subtitlePin?.entryId, '7');
    // ③ 用户得知道字幕还在后头，不能以为字幕功能没了。
    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.textContaining(t.anime_download_subs_deferred),
      ),
      findsOneWidget,
      reason: '推送成功必须说清字幕的时序',
    );
  });

  // 拍板台 design-b3-n1-jimaku-pin（选 a）：手选的 Jimaku 条目 / 语言作为任务的持久
  // 意图交给下载管线，不再只是预览。
  testWidgets('手选字幕条目后推送：条目 + 语言作为钉选随任务入队', (WidgetTester tester) async {
    final _FakeAppModel appModel = _FakeAppModel((http.Request req) async {
      final String url = req.url.toString();
      if (url.contains('/entries/search')) {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<Map<String, Object>>[
              <String, Object>{'id': 11, 'name': 'Auto First Entry'},
              <String, Object>{'id': 22, 'name': 'User Picked Entry'},
            ]),
          ),
          200,
        );
      }
      if (url.contains('/files')) {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<Map<String, Object>>[
              <String, Object>{
                'name': 'Test Anime - 01.ja.srt',
                'url': 'https://jimaku.cc/f/1.srt',
              },
            ]),
          ),
          200,
        );
      }
      return http.Response('', 404);
    });
    await pumpDialog(tester, appModel, torrent: _kTorrent);
    await tester.tap(find.byTooltip(t.anime_download_search).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('User Picked Entry'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Preview only'),
      findsNothing,
      reason: '条目 / 语言选择真的生效了，不再标「仅供预览」',
    );
    final String? language = tester
        .widget<JimakuLanguagePicker>(find.byType(JimakuLanguagePicker))
        .selectedLanguage;

    await tester.runAsync(() async {
      await tester.tap(find.text(t.anime_download_push));
      await untilRealAsync(
        () async {
          await tester.pump();
          return find.byType(SnackBar).evaluate().isNotEmpty;
        },
        what: 'push result SnackBar shown',
        interval: const Duration(milliseconds: 10),
      );
    });
    await tester.pump(const Duration(seconds: 1));

    final VideoDownloadSubtitlePin? pin =
        appModel.pipeline.enqueued.single.subtitlePin;
    expect(pin?.provider, VideoSubtitlePinProvider.jimaku);
    expect(pin?.entryId, '22');
    expect(pin?.language, language);
  });

  group('下载并订阅：按钮可用性与实际建订阅同一判据', () {
    FushiOutlinedButton subscribeButton(WidgetTester tester) =>
        tester.widget<FushiOutlinedButton>(
          find.ancestor(
            of: find.text(t.download_subscription_download_and_create),
            matching: find.byType(FushiOutlinedButton),
          ),
        );

    testWidgets('标题里没有分辨率：Nyaa 严格规则建不出来，按钮不可点并说明原因', (
      WidgetTester tester,
    ) async {
      final _SubscribingAppModel appModel = _SubscribingAppModel(
        (http.Request _) async => http.Response('[]', 200),
      );
      const NyaaTorrent noResolution = NyaaTorrent(
        title: '[Group] Test Anime - 01',
        torrentUrl: '',
        pageUrl: '',
        infoHash: 'dddddddddddddddddddddddddddddddddddddddd',
        seeders: 10,
        leechers: 0,
        downloads: 0,
        sizeText: '1 GiB',
        sizeBytes: null,
        categoryId: '1_2',
        trusted: false,
        remake: false,
        pubDate: null,
      );
      await pumpDialog(tester, appModel, torrent: noResolution);
      expect(subscribeButton(tester).onPressed, isNull);
      expect(
        find.text(t.download_subscription_unavailable_hint),
        findsOneWidget,
      );
    });

    testWidgets('有字幕组 + 分辨率：按钮可点；建订阅失败时说清任务已入队、对话框复位可重试', (
      WidgetTester tester,
    ) async {
      final _SubscribingAppModel appModel = _SubscribingAppModel(
        (http.Request _) async => http.Response('[]', 200),
      );
      await pumpDialog(tester, appModel, torrent: _kTorrent);
      expect(subscribeButton(tester).onPressed, isNotNull);

      await tester.tap(find.text(t.download_subscription_download_and_create));
      await pumpRealUntil(
        tester,
        () => find.byType(SnackBar).evaluate().isNotEmpty,
        what: '建订阅失败的 SnackBar 出现',
        realStep: const Duration(milliseconds: 10),
      );
      await tester.pump();

      expect(appModel.pipeline.enqueued, hasLength(1), reason: '任务照常入队');
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text(t.download_subscription_create_failed_queued),
        ),
        findsOneWidget,
        reason: '订阅没建成要明说，不能只说「已推送」',
      );
      expect(
        find.byType(AnimeDownloadDialog),
        findsOneWidget,
        reason: '留在对话框里让用户再点一次补订阅',
      );
      expect(
        subscribeButton(tester).onPressed,
        isNotNull,
        reason: '_pushing 必须复位，否则对话框卡死',
      );
    });
  });

  // PR#530 补的另一半：条目选择层的季号校验。落位层（按包内真实文件名反查）只能
  // 靠「集号严格相等」挡错配，可自动选中的条目本身就是 S1（编号 1-12）而包是 S2
  // 的 01-12 时集号照样相等 —— 必须在选条目这一层拦。
  testWidgets('季号校验：S1 条目遇上 S2 包不自动选，说明原因；用户手选照旧放行', (
    WidgetTester tester,
  ) async {
    const NyaaTorrent s2Pack = NyaaTorrent(
      title: '[Grp] Test Anime S2 01-03 [1080p]',
      torrentUrl: '',
      pageUrl: '',
      infoHash: 'dddddddddddddddddddddddddddddddddddddddd',
      seeders: 10,
      leechers: 0,
      downloads: 0,
      sizeText: '3 GiB',
      sizeBytes: null,
      categoryId: '1_2',
      trusted: false,
      remake: false,
      pubDate: null,
    );
    expect(s2Pack.season, 2, reason: '前提：种子标题能解析出季号');

    final List<String> requested = <String>[];
    final _FakeAppModel appModel = _FakeAppModel((http.Request req) async {
      final String url = req.url.toString();
      requested.add(url);
      if (url.contains('/entries/search')) {
        // 条目名不写季号 = 第一季（Jimaku 的 S1 条目就是这个形状），且没挂
        // anilist_id（文本回退搜出来的条目，正是错季的产地）。
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<Map<String, Object>>[
              <String, Object>{'id': 7, 'name': 'Wrong Season Entry'},
            ]),
          ),
          200,
        );
      }
      if (url.contains('/files')) {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<Map<String, Object>>[
              for (int ep = 1; ep <= 3; ep++)
                <String, Object>{
                  'name': 'Test Anime - 0$ep.ja.srt',
                  'url': 'https://jimaku.cc/f/$ep.srt',
                },
            ]),
          ),
          200,
        );
      }
      return http.Response('', 404);
    });
    await pumpDialog(tester, appModel, torrent: s2Pack);
    await tester.tap(find.byTooltip(t.anime_download_search).last);
    await tester.pumpAndSettle();

    // ① 没自动选中 → 一条字幕都没配上，连该条目的文件列表都不去拉。
    expect(
      find.text('Test Anime - 01.ja.srt'),
      findsNothing,
      reason: '错季条目的字幕不该被自动配上',
    );
    expect(
      requested.where((String u) => u.contains('/files')),
      isEmpty,
      reason: '没自动选中就不该拉它的文件',
    );
    // ② 不静默：说清「没有条目对得上第 2 季」。
    expect(
      find.text(t.anime_download_subs_season_mismatch(season: 2)),
      findsOneWidget,
      reason: '不自动选必须给理由，否则用户只看到「无字幕」',
    );
    // ③ 候选条目仍列在 picker 里，用户随时能手选。
    expect(find.text('Wrong Season Entry'), findsOneWidget);

    // ④ 用户手选 → 季号校验不拦：文件照拉，字幕照配，提示行消失。
    await tester.tap(find.text('Wrong Season Entry'));
    await tester.pumpAndSettle();
    expect(
      requested.where((String u) => u.contains('/files')),
      isNotEmpty,
      reason: '手选的条目必须照常加载',
    );
    expect(
      find.text('Test Anime - 01.ja.srt'),
      findsOneWidget,
      reason: '用户可能就是要另一季的字幕，不能拦',
    );
    expect(
      find.text(t.anime_download_subs_season_mismatch(season: 2)),
      findsNothing,
    );
  });

  // 反向：信息缺失不能把功能关掉。两边都拿不到季号时必须维持原有的「自动选首条」。
  testWidgets('季号校验：两边都拿不到 season 时仍照常自动选首条', (WidgetTester tester) async {
    expect(_kTorrent.season, isNull, reason: '前提：种子标题没有季号 token');
    final _FakeAppModel appModel = _FakeAppModel((http.Request req) async {
      final String url = req.url.toString();
      if (url.contains('/entries/search')) {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<Map<String, Object>>[
              <String, Object>{'id': 7, 'name': 'No Season Entry'},
            ]),
          ),
          200,
        );
      }
      if (url.contains('/files')) {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<Map<String, Object>>[
              <String, Object>{
                'name': 'Test Anime - 01.ja.srt',
                'url': 'https://jimaku.cc/f/1.srt',
              },
            ]),
          ),
          200,
        );
      }
      return http.Response('', 404);
    });
    await pumpDialog(tester, appModel, torrent: _kTorrent);
    await tester.tap(find.byTooltip(t.anime_download_search).last);
    await tester.pumpAndSettle();

    expect(
      find.text('Test Anime - 01.ja.srt'),
      findsOneWidget,
      reason: '拿不到季号就不校验，维持现状自动选，别因信息缺失把功能关掉',
    );
    expect(
      find.text(t.anime_download_subs_season_mismatch(season: 1)),
      findsNothing,
    );
  });

  // BUG-1309：确认阶段中段曾经是「条目选择器按自然高度排 + 字幕列表吃剩余
  // Expanded」。`JimakuEntryPicker` 换成整宽卡片后剩余高度掉到 62px：说明行一折行
  // 就 `RenderFlex overflowed by 10.0 pixels`（用户看到黄黑条纹），列表被压成 0 高
  // 度，一条字幕都不显示——而这一步的全部意义就是让用户确认要下哪些字幕。
  //
  // 判据钉两件事，缺一不可：**不许有溢出异常**，且**每一条字幕都真的构建出来**。
  // 只断言最后一条即可覆盖「列表高度不足 → 后面的条目不进 viewport 也就不构建」。
  testWidgets('BUG-1309 确认阶段：窄窗口下不溢出，且字幕条目全部可见', (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    // 整季包 → 两行说明（时序 + 集号未核对），正是原先撑爆 62px 的组合。
    const NyaaTorrent seasonPack = NyaaTorrent(
      title: '[Grp] Test Anime S01 Batch [1080p]',
      torrentUrl: '',
      pageUrl: '',
      infoHash: 'dddddddddddddddddddddddddddddddddddddddd',
      seeders: 10,
      leechers: 0,
      downloads: 0,
      sizeText: '10 GiB',
      sizeBytes: null,
      categoryId: '1_2',
      trusted: false,
      remake: false,
      pubDate: null,
    );

    for (final Size size in <Size>[
      const Size(800, 600),
      const Size(360, 640),
    ]) {
      tester.view.physicalSize = size;
      final _FakeAppModel appModel = _FakeAppModel((http.Request req) async {
        final String url = req.url.toString();
        if (url.contains('/entries/search')) {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode(<Map<String, Object>>[
                // 两个条目：单条目时选择器矮，覆盖不到「选择器把列表挤没」。
                <String, Object>{'id': 71, 'name': 'Season Entry A'},
                <String, Object>{'id': 72, 'name': 'Season Entry B'},
              ]),
            ),
            200,
          );
        }
        if (url.contains('/files')) {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode(<Map<String, Object>>[
                for (int ep = 1; ep <= 3; ep++)
                  <String, Object>{
                    'name': 'Test Anime - 0$ep.ja.srt',
                    'url': 'https://jimaku.cc/f/$ep.srt',
                  },
              ]),
            ),
            200,
          );
        }
        return http.Response('', 404);
      });

      await pumpDialog(tester, appModel, torrent: seasonPack);
      await tester.tap(find.byTooltip(t.anime_download_search).last);
      await tester.pumpAndSettle();

      expect(
        tester.takeException(),
        isNull,
        reason: '$size：确认阶段不许有 RenderFlex 溢出（用户会看到黄黑溢出条纹）',
      );
      expect(
        find.text(t.anime_download_subs_episodes_unverified),
        findsOneWidget,
        reason: '$size：整季包的「集号未核对」说明行必须还在',
      );
      for (int ep = 1; ep <= 3; ep++) {
        expect(
          find.text('Test Anime - 0$ep.ja.srt'),
          findsOneWidget,
          reason: '$size：第 $ep 条字幕必须真的构建出来（列表不能被压成 0 高度）',
        );
      }
    }
  });

  // 拍板台 cxBASRELn9：种子结果行 / 确认页都能「复制下载链接」，交给外部离线下载。
  group('复制下载链接', () {
    test('torrentCopyableLink：合法 infoHash 给磁力；缺 hash 退回 .torrent；都没有不给', () {
      expect(torrentCopyableLink(_kTorrent), _kTorrent.magnet);
      expect(
        torrentCopyableLink(_kTorrent),
        startsWith('magnet:?xt=urn:btih:${'a' * 40}&dn='),
      );
      expect(torrentCopyableLink(_torrentWith(seeders: 1)), isNull);
      const NyaaTorrent urlOnly = NyaaTorrent(
        title: 'x',
        torrentUrl: 'https://nyaa.si/download/9.torrent',
        pageUrl: '',
        infoHash: 'not-a-hash',
        seeders: 0,
        leechers: 0,
        downloads: 0,
        sizeText: '',
        sizeBytes: null,
        categoryId: '1_0',
        trusted: false,
        remake: false,
        pubDate: null,
      );
      expect(
        torrentCopyableLink(urlOnly),
        'https://nyaa.si/download/9.torrent',
      );
    });

    List<String> captureClipboard(WidgetTester tester) {
      final List<String> clips = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (MethodCall call) async {
          if (call.method == 'Clipboard.setData') {
            final Map<Object?, Object?> args =
                call.arguments as Map<Object?, Object?>;
            clips.add(args['text']! as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      return clips;
    }

    testWidgets('结果行：复制该行磁力，且不进入确认推送阶段、不推送', (WidgetTester tester) async {
      final List<String> clips = captureClipboard(tester);
      final _FakeAppModel appModel = _FakeAppModel((http.Request req) async {
        return http.Response.bytes(_kSortHtml.codeUnits, 200);
      });
      await pumpDialog(tester, appModel);
      await tester.tap(find.byTooltip(t.anime_download_search).first);
      await tester.pumpAndSettle();

      final Finder copyButtons = find.byTooltip(t.anime_download_copy_link);
      expect(copyButtons, findsNWidgets(3), reason: '每个结果行一个复制入口');

      // 默认做种数降序：第二行是 middle（hash c…）。
      await tester.tap(copyButtons.at(1));
      await tester.pumpAndSettle();

      expect(clips, hasLength(1));
      expect(
        clips.single,
        startsWith('magnet:?xt=urn:btih:${'c' * 40}&dn=middle'),
      );
      expect(find.text(t.anime_download_push), findsNothing, reason: '复制不是选种');
      expect(appModel.pipeline.enqueued, isEmpty, reason: '复制不入队');
    });

    testWidgets('确认阶段：标题行的复制按钮给选中种子的磁力', (WidgetTester tester) async {
      final List<String> clips = captureClipboard(tester);
      final _FakeAppModel appModel = _FakeAppModel(
        (http.Request req) async => http.Response('[]', 200),
      );
      await pumpDialog(tester, appModel, torrent: _kTorrent);
      expect(find.text(t.anime_download_push), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('anime-download-confirm-copy-link')),
      );
      await tester.pumpAndSettle();

      expect(clips, <String>[_kTorrent.magnet]);
      expect(appModel.pipeline.enqueued, isEmpty);
    });
  });
}

NyaaTorrent _torrentWith({
  required int seeders,
  int? sizeBytes,
  DateTime? pubDate,
}) {
  return NyaaTorrent(
    title: 't',
    torrentUrl: '',
    pageUrl: '',
    infoHash: '',
    seeders: seeders,
    leechers: 0,
    downloads: 0,
    sizeText: '',
    sizeBytes: sizeBytes,
    categoryId: '1_0',
    trusted: false,
    remake: false,
    pubDate: pubDate,
  );
}
