import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/mining/galgame_library_query.dart';
import 'package:fushi/src/pages/implementations/games/galgame_home_model.dart';
import 'package:fushi/src/pages/implementations/games/galgame_item_menu.dart';
import 'package:fushi/src/pages/implementations/games/galgame_library_view_request.dart';
import 'package:fushi/src/utils/misc/reveal_in_file_manager.dart'
    show currentRevealHost;

/// 游戏首页的纯函数：状态计数、库页视图请求、上下文菜单清单（与游戏库卡片同序
/// 同项）。
void main() {
  // 纯函数测试不走 testWidgets，切 slang 语言要先有 binding（setLocale 会碰
  // WidgetsBinding.instance）。
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  GalgameEntry entry(String id, GalgamePlayStatus status) => GalgameEntry(
    id: id,
    name: id,
    exePath: 'Z:\\$id.exe',
    workdir: r'Z:\',
    addedAt: DateTime(2026),
    playStatus: status,
  );

  test('countGalgamePlayStatuses：6 档都有键', () {
    final Map<GalgamePlayStatus, int> counts =
        countGalgamePlayStatuses(<GalgameEntry>[
          entry('a', GalgamePlayStatus.playing),
          entry('b', GalgamePlayStatus.playing),
          entry('c', GalgamePlayStatus.dropped),
        ]);
    expect(counts.length, GalgamePlayStatus.values.length);
    expect(counts[GalgamePlayStatus.playing], 2);
    expect(counts[GalgamePlayStatus.dropped], 1);
    expect(counts[GalgamePlayStatus.unset], 0);
  });

  test('kGalgameHomeStatusOrder 覆盖全部 6 档且不重复', () {
    expect(kGalgameHomeStatusOrder.toSet(), GalgamePlayStatus.values.toSet());
    expect(kGalgameHomeStatusOrder.length, GalgamePlayStatus.values.length);
  });

  group('GalgameLibraryViewRequest', () {
    const GalgameLibraryView base = GalgameLibraryView(
      search: 'abc',
      status: GalgamePlayStatus.onHold,
      hideNsfw: true,
    );

    test('「全部 ›」= 按最近游玩倒序、清状态筛选、保留 hideNsfw', () {
      final GalgameLibraryView v =
          const GalgameLibraryViewRequest.recentlyPlayed().applyTo(base);
      expect(v.sortField, GalgameSortField.lastPlayed);
      expect(v.ascending, isFalse);
      expect(v.status, isNull);
      expect(v.search, isEmpty);
      expect(v.hideNsfw, isTrue);
    });

    test('状态图例 = 只换状态筛选', () {
      final GalgameLibraryView v = const GalgameLibraryViewRequest.status(
        GalgamePlayStatus.played,
      ).applyTo(base);
      expect(v.status, GalgamePlayStatus.played);
      expect(v.sortField, base.sortField);
      expect(v.ascending, base.ascending);
    });
  });

  test('「通关」开关：标记写玩过，取消写回在玩（不清成未设置）', () {
    for (final GalgamePlayStatus status in GalgamePlayStatus.values) {
      expect(
        galgameClearedToggleTarget(status),
        status == GalgamePlayStatus.played
            ? GalgamePlayStatus.playing
            : GalgamePlayStatus.played,
        reason: '$status',
      );
    }
  });

  test('上下文菜单：与游戏库卡片同序同项（详情在前、移除进危险区）', () {
    final List<GalgameItemMenuItem> items = galgameItemMenuItems(
      entry('g', GalgamePlayStatus.unset),
    );
    final List<GalgameItemAction> expected = <GalgameItemAction>[
      GalgameItemAction.detail,
      GalgameItemAction.status,
      GalgameItemAction.cleared,
      GalgameItemAction.stats,
      GalgameItemAction.rename,
      GalgameItemAction.cover,
      GalgameItemAction.onlineCover,
      GalgameItemAction.autoCover,
      GalgameItemAction.scrape,
      GalgameItemAction.collect,
      GalgameItemAction.tags,
      GalgameItemAction.privacy,
      GalgameItemAction.language,
      if (Platform.isWindows) GalgameItemAction.hookWorkbench,
      if (Platform.isWindows) GalgameItemAction.upscaling,
      if (Platform.isWindows) GalgameItemAction.japaneseLocale,
      if (currentRevealHost() != null) GalgameItemAction.fileLocation,
      GalgameItemAction.remove,
    ];
    expect(items.map((GalgameItemMenuItem i) => i.action).toList(), expected);
    expect(
      items
          .where((GalgameItemMenuItem i) => i.danger)
          .map((GalgameItemMenuItem i) => i.action)
          .toList(),
      <GalgameItemAction>[GalgameItemAction.remove],
    );
    expect(items.first.label, t.game_view_detail);
  });
}
