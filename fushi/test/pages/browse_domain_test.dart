import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/media/download_tasks/download_task_entry.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/media/online/host/online_sources_section.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/implementations/browse/browse_domain.dart';
import 'package:fushi/src/pages/implementations/browse_navigation.dart';
import 'package:fushi/src/platform/host_platform.dart';

/// 浏览页导航状态（[BrowseSelection]）：切页签保持内容域、跳转请求、可见域门控。
void main() {
  DownloadTaskWorkFocus focusOn(String title) => DownloadTaskWorkFocus(
    title: title,
    matchesIdentity: (DownloadTaskWorkIdentity _) => false,
  );

  const List<BrowseDomain> discovery = BrowseDomain.values;
  const List<BrowseDomain> online = <BrowseDomain>[
    BrowseDomain.video,
    BrowseDomain.manga,
    BrowseDomain.books,
  ];

  group('内容域在发现与在线源之间保持', () {
    test('在一处选了漫画，另一处也是漫画', () {
      final BrowseSelection s = BrowseSelection();
      expect(s.domainIn(discovery), BrowseDomain.video, reason: '默认第一个可见域');
      s.domain = BrowseDomain.manga;
      expect(s.domainIn(discovery), BrowseDomain.manga);
      expect(s.domainIn(online), BrowseDomain.manga);
    });

    test('那边没有这一域时落第一个可见域，切回来仍是原来的域', () {
      final BrowseSelection s = BrowseSelection()..domain = BrowseDomain.games;
      expect(s.domainIn(online), BrowseDomain.video);
      expect(s.domainIn(discovery), BrowseDomain.games);
    });

    test('一个可见域都没有时为 null', () {
      expect(BrowseSelection().domainIn(const <BrowseDomain>[]), isNull);
    });

    test('接力进下载按方向落端，不动内容域', () {
      final BrowseSelection s = BrowseSelection()..domain = BrowseDomain.books;
      s.realignDownloads(forward: false);
      expect(s.downloadsSection, BrowseDownloadsSection.subscriptions);
      s.realignDownloads(forward: true);
      expect(s.downloadsSection, BrowseDownloadsSection.tasks);
      expect(s.domain, BrowseDomain.books);
    });
  });

  group('外部跳转请求', () {
    test('首次挂载：请求优先于 initialTab / initialDownloadsSection', () {
      final DownloadTaskWorkFocus focus = focusOn('A');
      final BrowseSelection s = BrowseSelection(
        initialTab: BrowseTab.sources,
        request: BrowseNavigationRequest(
          BrowseTab.downloads,
          downloadsSection: BrowseDownloadsSection.subscriptions,
          downloadsWorkFocus: focus,
        ),
      );
      expect(s.tab, BrowseTab.downloads);
      expect(s.downloadsSection, BrowseDownloadsSection.subscriptions);
      expect(s.downloadsWorkFocus, same(focus));
    });

    test('没有请求时用 initialTab / initialDownloadsSection', () {
      final BrowseSelection s = BrowseSelection(
        initialTab: BrowseTab.downloads,
        initialDownloadsSection: BrowseDownloadsSection.subscriptions,
      );
      expect(s.tab, BrowseTab.downloads);
      expect(s.downloadsSection, BrowseDownloadsSection.subscriptions);
      expect(BrowseSelection().tab, isNull);
    });

    test('扩展落在在线源那一槽的「扩展目录」节，来源落「已装来源」', () {
      final BrowseSelection s = BrowseSelection(
        initialTab: BrowseTab.extensions,
      );
      expect(s.tab, BrowseTab.sources);
      expect(s.onlineSection, OnlineSourcesSection.extensions);
      s.applyRequest(BrowseNavigationRequest(BrowseTab.sources));
      expect(s.onlineSection, OnlineSourcesSection.sources);
      s.applyRequest(BrowseNavigationRequest(BrowseTab.extensions));
      expect(s.tab, BrowseTab.sources);
      expect(s.onlineSection, OnlineSourcesSection.extensions);
    });

    test('已挂载时跳到下载：保留内容域与在线源那一节，旧的作品定位被覆盖', () {
      final BrowseSelection s =
          BrowseSelection(
              request: BrowseNavigationRequest(
                BrowseTab.downloads,
                downloadsWorkFocus: focusOn('old'),
              ),
            )
            ..domain = BrowseDomain.manga
            ..onlineSection = OnlineSourcesSection.stores;
      s.applyRequest(BrowseNavigationRequest(BrowseTab.downloads));
      expect(s.domain, BrowseDomain.manga);
      expect(s.onlineSection, OnlineSourcesSection.stores);
      expect(s.downloadsWorkFocus, isNull);
    });
  });

  group('可见域门控', () {
    tearDown(() => debugHostPlatformOverride = null);

    ModuleVisibility without(Set<ModuleId> off) =>
        ModuleVisibility(ModuleId.values.toSet().difference(off));

    test('发现：顺序固定，关掉的模块不出，游戏只在本机游戏库形态出', () {
      expect(
        visibleDiscoveryDomains(
          without(<ModuleId>{}),
          gamesForm: GamesModuleForm.localLibrary,
        ),
        BrowseDomain.values,
      );
      expect(
        visibleDiscoveryDomains(
          without(<ModuleId>{ModuleId.video}),
          gamesForm: GamesModuleForm.localLibrary,
        ),
        <BrowseDomain>[
          BrowseDomain.manga,
          BrowseDomain.books,
          BrowseDomain.games,
        ],
      );
      expect(
        visibleDiscoveryDomains(without(<ModuleId>{}), gamesForm: null),
        isNot(contains(BrowseDomain.games)),
      );
    });

    test('在线源：没有游戏域；关掉的模块不出；iOS 合规门关掉全部', () {
      debugHostPlatformOverride = HostPlatform.windows;
      final List<BrowseDomain> all = visibleOnlineDomains(
        without(<ModuleId>{}),
      );
      expect(all, isNot(contains(BrowseDomain.games)));
      expect(all, contains(BrowseDomain.manga));
      expect(
        visibleOnlineDomains(without(<ModuleId>{ModuleId.manga})),
        isNot(contains(BrowseDomain.manga)),
      );
      debugHostPlatformOverride = HostPlatform.ios;
      expect(visibleOnlineDomains(without(<ModuleId>{})), isEmpty);
    });

    test('在线源域与内容域一一对应', () {
      for (final OnlineSourceKind kind in OnlineSourceKind.values) {
        expect(BrowseDomain.ofOnlineKind(kind).onlineKind, kind);
      }
    });
  });
}
