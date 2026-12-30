import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/airing_calendar_loader.dart';
import 'package:fushi/src/media/video/airing_week.dart';
import 'package:fushi/src/media/video/anilist_client.dart';
import 'package:fushi/src/pages/implementations/ai_video_acquisition_page.dart';
import 'package:fushi/src/pages/implementations/airing_calendar_page.dart';
import 'package:fushi/src/pages/implementations/discovery/video/video_hot_board.dart';
import 'package:fushi/src/pages/implementations/video_discovery_detail_page.dart';
import 'package:fushi/src/pages/implementations/video_discovery_page.dart';

import 'package:fushi/src/utils/components/fushi_floating_chrome.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart'
    show FushiShellActionsSlot, FushiShellTitleScope;
import 'package:fushi_engine/media/video/acquisition/video_acquisition_models.dart';
import 'package:fushi_engine/media/video/acquisition/video_acquisition_view.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart'
    hide VideoDiscoveryPage;
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';

import 'browse/browse_shell_harness.dart';

Finder _key(String value) => find.byKey(ValueKey<String>(value));

/// 骨架与转圈是无限动画，pumpAndSettle 不会停：按固定时长推帧。
Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

/// 三种外观 × 宽窄各跑一遍。
void _everySkin(
  String name,
  Future<void> Function(WidgetTester tester, BrowseSkin skin, bool wide) body,
) {
  for (final BrowseSkin skin in BrowseSkin.values) {
    for (final Size size in const <Size>[kBrowseWide, kBrowseNarrow]) {
      final bool wide = size == kBrowseWide;
      testWidgets(
        '$name（${skin.name} ${wide ? '宽' : '窄'}）',
        (WidgetTester tester) => body(tester, skin, wide),
      );
    }
  }
}

// ---------------------------------------------------------------------------
// 放送日历
// ---------------------------------------------------------------------------

AniListAiringEpisode _episode(int id, DateTime day, int hour, String title) =>
    AniListAiringEpisode(
      mediaId: id,
      episode: id,
      airingAtSeconds:
          DateTime(day.year, day.month, day.day, hour).millisecondsSinceEpoch ~/
          1000,
      media: AniListMedia(id: id, native: title),
    );

class _Calendar {
  final List<AiringCalendarRequest> requests = <AiringCalendarRequest>[];
  Exception? error;
  Completer<void>? gate;

  Future<AiringCalendarSnapshot> load(AiringCalendarRequest request) async {
    requests.add(request);
    await gate?.future;
    if (error case final Exception error) throw error;
    final DateTime start = request.weekStart;
    return AiringCalendarSnapshot(
      libraryAnilistIds: const <int>{1},
      subscribedAnilistIds: const <int>{2},
      episodes: <AniListAiringEpisode>[
        for (int day = 0; day < 7; day++) ...<AniListAiringEpisode>[
          _episode(
            1,
            DateTime(start.year, start.month, start.day + day),
            9,
            '在库 $day',
          ),
          _episode(
            2,
            DateTime(start.year, start.month, start.day + day),
            12,
            '订阅 $day',
          ),
          _episode(
            3,
            DateTime(start.year, start.month, start.day + day),
            20,
            '没追 $day',
          ),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// AI 对话
// ---------------------------------------------------------------------------

class _FakeSession implements VideoAcquisitionSession {
  _FakeSession(this.view);

  @override
  VideoAcquisitionView view;
  final List<(VideoAcquisitionSlot, String)> chosen =
      <(VideoAcquisitionSlot, String)>[];
  int restarts = 0;

  @override
  Stream<VideoAcquisitionView> get views =>
      const Stream<VideoAcquisitionView>.empty();

  @override
  Future<void> choose(
    VideoAcquisitionSlot slot,
    String optionId, {
    bool? remember,
  }) async => chosen.add((slot, optionId));

  @override
  Future<void> restart() async => restarts++;
  @override
  Future<void> submitText(String text) async {}
  @override
  Future<void> confirm() async {}
  @override
  Future<void> cancel() async {}
  @override
  Future<void> toggleFranchiseEntry(int index) async {}
  @override
  void dispose() {}
}

const VideoAcquisitionQuestion _resourceQuestion = VideoAcquisitionQuestion(
  slot: VideoAcquisitionSlot.resource,
  options: <VideoAcquisitionOption>[
    VideoAcquisitionOption(id: kVideoAcquisitionOptionConfirm),
    VideoAcquisitionOption(id: kVideoAcquisitionOptionNext),
    VideoAcquisitionOption(id: kVideoAcquisitionOptionCancel),
  ],
);

const VideoAcquisitionView _confirmView = VideoAcquisitionView(
  stage: VideoAcquisitionStage.awaitingResourceConfirm,
  transcript: <VideoAcquisitionMessage>[
    VideoAcquisitionUserMessage('星环纪元'),
    VideoAcquisitionAssistantMessage(
      VideoAcquisitionSay(VideoAcquisitionSayKind.question),
      question: _resourceQuestion,
    ),
  ],
  question: _resourceQuestion,
  selection: VideoAcquisitionSelectionView(
    title: '星环纪元',
    mode: VideoAcquisitionMode.subscribe,
    releaseGroup: 'Group',
    quality: '1080p',
    targetLabel: '番剧目录',
  ),
);

// ---------------------------------------------------------------------------
// 作品
// ---------------------------------------------------------------------------

VideoDiscoveryItem _item(int id, {String? overview}) => VideoDiscoveryItem(
  reference: VideoMediaReference(
    providerId: 'test',
    mediaId: '$id',
    mediaKind: VideoMetadataMediaKind.tv,
    discoveryCategory: VideoDiscoveryCategory.anime,
    title: '作品 $id',
    originalTitle: '原名 $id',
    year: 2026,
  ),
  overview: overview,
  score: 8.4,
);

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  _everySkin('发现页嵌在浏览外壳里：AI 平铺在顶栏，订阅 / 下载任务 / 刷新在「⋯」', (
    WidgetTester tester,
    BrowseSkin skin,
    bool wide,
  ) async {
    int ai = 0;
    int subscriptions = 0;
    final FushiShellActionsSlot slot = FushiShellActionsSlot();
    addTearDown(slot.dispose);
    await pumpBrowseShell(
      tester,
      FushiShellTitleScope(
        title: '浏览',
        actionsSlot: slot,
        child: FushiFloatingChromeScope(
          controller: FushiFloatingChromeController(),
          child: FushiFloatingChromeOverlay(
            masthead: true,
            chrome: FushiFloatingChromeBar(
              slot: slot,
              tier: null,
              tabs: const SizedBox.shrink(),
            ),
            child: VideoDiscoveryPage(
              navigation: const SizedBox.shrink(),
              controller: const EmptyVideoDiscoveryController(),
              embedded: true,
              actions: VideoDiscoveryActions(
                onAiAcquire: (_) => ai++,
                onOpenSubscriptions: () => subscriptions++,
                onOpenDownloads: () {},
              ),
            ),
          ),
        ),
      ),
      skin: skin,
      size: wide ? kBrowseWide : kBrowseNarrow,
    );
    await _settle(tester);
    expect(_key('video-discovery-ai-acquire'), findsOneWidget);
    await tester.tap(_key('video-discovery-ai-acquire'));
    expect(ai, 1);
    await tester.tap(_key('video-discovery-more'));
    await _settle(tester);
    expect(_key('video-discovery-open-downloads'), findsOneWidget);
    expect(_key('video-discovery-refresh'), findsOneWidget);
    await tester.tap(_key('video-discovery-open-subscriptions'));
    await _settle(tester);
    expect(subscriptions, 1);
    expect(tester.takeException(), isNull);
  });

  group('放送日历', () {
    _everySkin('宽窗七列、窄窗按天切换', (
      WidgetTester tester,
      BrowseSkin skin,
      bool wide,
    ) async {
      final _Calendar calendar = _Calendar();
      await pumpBrowseShell(
        tester,
        AiringCalendarPage(loader: calendar.load),
        skin: skin,
        size: wide ? kBrowseWide : kBrowseNarrow,
      );
      await _settle(tester);
      final int today = daysBetweenLocalDates(
        localWeekStart(DateTime.now()),
        DateTime.now(),
      );
      expect(calendar.requests.single.day, isNull, reason: '一次取整周');
      expect(find.text('在库 $today'), findsOneWidget);
      final int other = today == 0 ? 1 : 0;
      if (wide) {
        for (int day = 0; day < 7; day++) {
          expect(find.text('在库 $day'), findsOneWidget);
        }
      } else {
        expect(find.text('在库 $other'), findsNothing);
        await tester.tap(_key('airing-calendar-day-${other + 1}'));
        await _settle(tester);
        expect(find.text('在库 $other'), findsOneWidget);
        expect(find.text('在库 $today'), findsNothing);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('「我在追的」只留已入库与已订阅，不另取数', (WidgetTester tester) async {
      final _Calendar calendar = _Calendar();
      await pumpBrowseShell(
        tester,
        AiringCalendarPage(loader: calendar.load),
        skin: BrowseSkin.fushi,
        size: kBrowseWide,
      );
      await _settle(tester);
      expect(find.text('没追 0'), findsOneWidget);
      await tester.tap(find.text(t.download_airing_calendar_filter_mine));
      await _settle(tester);
      expect(find.text('在库 0'), findsOneWidget);
      expect(find.text('订阅 0'), findsOneWidget);
      expect(find.text('没追 0'), findsNothing);
      expect(calendar.requests, hasLength(1));
    });

    testWidgets('换周取那一周；窄窗划过周日进下一周', (WidgetTester tester) async {
      final _Calendar calendar = _Calendar();
      await pumpBrowseShell(
        tester,
        AiringCalendarPage(loader: calendar.load),
        skin: BrowseSkin.fushi,
        size: kBrowseNarrow,
      );
      await _settle(tester);
      final DateTime first = calendar.requests.single.weekStart;
      await tester.tap(_key('airing-calendar-day-7'));
      await _settle(tester);
      expect(find.text('在库 6'), findsOneWidget);
      await tester.fling(find.text('在库 6'), const Offset(-240, 0), 1200);
      await _settle(tester);
      expect(calendar.requests, hasLength(2));
      expect(daysBetweenLocalDates(first, calendar.requests.last.weekStart), 7);
      expect(find.text('在库 0'), findsOneWidget);
    });

    testWidgets('宽窗上一周 / 下一周按钮', (WidgetTester tester) async {
      final _Calendar calendar = _Calendar();
      await pumpBrowseShell(
        tester,
        AiringCalendarPage(loader: calendar.load),
        skin: BrowseSkin.fushi,
        size: kBrowseWide,
      );
      await _settle(tester);
      await tester.tap(_key('airing-calendar-week-prev'));
      await _settle(tester);
      expect(
        daysBetweenLocalDates(
          calendar.requests.first.weekStart,
          calendar.requests.last.weekStart,
        ),
        -7,
      );
    });

    testWidgets('加载中是骨架，失败如实报错并能强制重试', (WidgetTester tester) async {
      final _Calendar calendar = _Calendar()
        ..gate = Completer<void>()
        ..error = const FormatException('anilist down');
      await pumpBrowseShell(
        tester,
        AiringCalendarPage(loader: calendar.load),
        skin: BrowseSkin.fushi,
        size: kBrowseWide,
      );
      expect(_key('airing-calendar-skeleton'), findsOneWidget);
      calendar.gate!.complete();
      await _settle(tester);
      expect(find.text(t.download_airing_calendar_error), findsOneWidget);
      expect(find.textContaining('anilist down'), findsOneWidget);
      calendar.error = null;
      await tester.tap(_key('airing-calendar-retry'));
      await _settle(tester);
      expect(calendar.requests.last.force, isTrue);
      expect(find.text('在库 0'), findsOneWidget);
    });
  });

  group('作品详情', () {
    _everySkin('资料、演职员与动作都在，不溢出', (
      WidgetTester tester,
      BrowseSkin skin,
      bool wide,
    ) async {
      await pumpBrowseShell(
        tester,
        VideoDiscoveryDetailPage(
          item: _item(1, overview: '简介正文'),
          actions: VideoDiscoveryActions(
            onSearchResource: (_, _) async {},
            onSubscribe: (_, _) async {},
            onSearchSubtitle: (_, _) async {},
            onAiAcquire: (_) {},
            onOpenDownloads: () {},
            loadDetails: (VideoDiscoveryItem item) async =>
                VideoDiscoveryDetailData(
                  item: item,
                  facts: const <VideoDiscoveryFact>[
                    VideoDiscoveryFact(label: '状态', value: '完结'),
                  ],
                  people: <VideoDiscoveryPerson>[
                    for (int i = 0; i < 9; i++)
                      VideoDiscoveryPerson(name: '演员 $i', role: '角色 $i'),
                  ],
                ),
          ),
        ),
        skin: skin,
        size: wide ? kBrowseWide : kBrowseNarrow,
      );
      await _settle(tester);
      for (final String text in <String>[
        '简介正文',
        '原名 1',
        '完结',
        '演员 0',
        '角色 0',
        t.video_discovery_find_resource,
      ]) {
        expect(find.text(text), findsOneWidget, reason: text);
      }
      const List<String> secondary = <String>[
        'video-discovery-search-subtitle',
        'video-discovery-detail-ai-acquire',
        'video-discovery-detail-downloads-menu',
      ];
      expect(_key('video-discovery-subscribe'), findsOneWidget);
      if (wide) {
        // 三栏：资料在获取途径右边。
        expect(
          tester.getTopLeft(find.text('完结')).dx,
          greaterThan(tester.getTopRight(find.text('简介正文')).dx),
        );
        expect(_key('video-discovery-detail-more'), findsNothing);
      } else {
        await tester.tap(_key('video-discovery-detail-more'));
        await _settle(tester);
      }
      for (final String id in secondary) {
        expect(_key(id), findsOneWidget, reason: id);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('演职员先列六位，展开看全', (WidgetTester tester) async {
      await pumpBrowseShell(
        tester,
        VideoDiscoveryDetailPage(
          item: _item(1),
          actions: VideoDiscoveryActions(
            loadDetails: (VideoDiscoveryItem item) async =>
                VideoDiscoveryDetailData(
                  item: item,
                  people: <VideoDiscoveryPerson>[
                    for (int i = 0; i < 9; i++)
                      VideoDiscoveryPerson(name: '演员 $i'),
                  ],
                ),
          ),
        ),
        skin: BrowseSkin.fushi,
        size: kBrowseWide,
      );
      await _settle(tester);
      expect(find.text('演员 5'), findsOneWidget);
      expect(find.text('演员 6'), findsNothing);
      await tester.ensureVisible(_key('video-discovery-people-toggle'));
      await tester.tap(_key('video-discovery-people-toggle'));
      await _settle(tester);
      expect(find.text('演员 8'), findsOneWidget);
    });
  });

  group('AI 对话', () {
    _everySkin('准备下载：列已定条件，确认与换版本直接落选项', (
      WidgetTester tester,
      BrowseSkin skin,
      bool wide,
    ) async {
      final _FakeSession session = _FakeSession(_confirmView);
      await pumpBrowseShell(
        tester,
        AiVideoAcquisitionPage(service: session),
        skin: skin,
        size: wide ? kBrowseWide : kBrowseNarrow,
      );
      await _settle(tester);
      final Finder panel = _key('ai-video-acquire-selection');
      expect(panel, findsOneWidget);
      for (final String text in <String>[
        t.ai_video_acquire_panel_title,
        t.ai_video_acquire_option_subscribe,
        'Group',
        '1080p',
        '番剧目录',
      ]) {
        expect(
          find.descendant(of: panel, matching: find.text(text)),
          findsOneWidget,
          reason: text,
        );
      }
      // 没定的条件不列。
      expect(find.text(t.ai_video_acquire_panel_size), findsNothing);
      if (wide) {
        expect(
          tester.getTopLeft(panel).dx,
          greaterThan(
            tester.getTopRight(_key('ai-video-acquire-transcript')).dx,
          ),
        );
      }
      final Finder next = _key('ai-video-acquire-option-resource-next');
      expect(next, findsOneWidget);
      await tester.ensureVisible(next);
      await tester.tap(next);
      final Finder confirm = _key('ai-video-acquire-option-resource-confirm');
      expect(confirm, findsOneWidget);
      await tester.ensureVisible(confirm);
      await tester.tap(confirm);
      await _settle(tester);
      expect(session.chosen, <(VideoAcquisitionSlot, String)>[
        (VideoAcquisitionSlot.resource, kVideoAcquisitionOptionNext),
        (VideoAcquisitionSlot.resource, kVideoAcquisitionOptionConfirm),
      ]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('还没定条件时宽窗面板给空态；重新开始直接调会话', (WidgetTester tester) async {
      final _FakeSession session = _FakeSession(
        const VideoAcquisitionView(
          stage: VideoAcquisitionStage.awaitingWorkChoice,
          transcript: <VideoAcquisitionMessage>[
            VideoAcquisitionUserMessage('星环'),
          ],
          question: VideoAcquisitionQuestion(
            slot: VideoAcquisitionSlot.work,
            preselectedIndex: 0,
            options: <VideoAcquisitionOption>[
              VideoAcquisitionOption(id: '0', label: '星环纪元', hint: '2026'),
              VideoAcquisitionOption(id: kVideoAcquisitionOptionNone),
            ],
          ),
          workCandidateCategories: <VideoDiscoveryCategory?>[
            VideoDiscoveryCategory.anime,
          ],
        ),
      );
      await pumpBrowseShell(
        tester,
        AiVideoAcquisitionPage(service: session),
        skin: BrowseSkin.fushi,
        size: kBrowseWide,
      );
      await _settle(tester);
      expect(find.text(t.ai_video_acquire_panel_empty), findsOneWidget);
      // 作品候选是带海报的卡片：名字与「年份 · 类别」分两行。
      expect(find.text('星环纪元'), findsOneWidget);
      expect(
        find.text('2026 · ${t.video_discovery_category_anime}'),
        findsOneWidget,
      );
      await tester.tap(_key('ai-video-acquire-option-work-0'));
      await tester.tap(_key('ai-video-acquire-restart'));
      await _settle(tester);
      expect(session.chosen, <(VideoAcquisitionSlot, String)>[
        (VideoAcquisitionSlot.work, '0'),
      ]);
      expect(session.restarts, 1);
    });
  });

  group('热门榜', () {
    _everySkin('五条榜单，不溢出', (
      WidgetTester tester,
      BrowseSkin skin,
      bool wide,
    ) async {
      final List<String> opened = <String>[];
      await pumpBrowseShell(
        tester,
        SingleChildScrollView(
          child: VideoHotBoard(
            items: <VideoDiscoveryItem>[
              for (int i = 1; i < 9; i++) _item(i, overview: '简介 $i'),
            ],
            posterOf: (_) => null,
            kindOf: (_) => '动画',
            onOpen: (VideoDiscoveryItem item) =>
                opened.add(item.reference.title),
            actions: const VideoDiscoveryActions(),
          ),
        ),
        skin: skin,
        size: wide ? kBrowseWide : kBrowseNarrow,
      );
      await _settle(tester);
      expect(find.text('作品 5'), findsWidgets);
      expect(find.text('作品 6'), findsNothing);
      await tester.tap(find.text('作品 3').last);
      await _settle(tester);
      if (wide) {
        expect(find.text('简介 3'), findsOneWidget);
        expect(opened, isEmpty);
      } else {
        expect(opened, <String>['作品 3']);
      }
      expect(tester.takeException(), isNull);
    });
  });
}
