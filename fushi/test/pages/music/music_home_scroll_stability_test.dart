import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/music/server/interconnect_music_catalog.dart';
import 'package:fushi/src/media/music/server/interconnect_music_client.dart'
    show InterconnectMusicHosts;
import 'package:fushi/src/media/privacy/media_visibility.dart'
    show MediaLockSession;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/music/music_library_page.dart';
import 'package:fushi/src/utils/components/fushi_continue_blocks.dart'
    show FushiBlockSectionTitle;
import 'package:fushi/src/utils/components/fushi_cover_block.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show FushiFloatingChromeController, FushiFloatingChromeScope;
import 'package:fushi/src/utils/components/fushi_focus_ring.dart';
import 'package:fushi/src/utils/misc/smooth_wheel_scroll.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_music/fushi_music.dart' show MusicPluginRelayedPlugin;
import 'package:fushi_music/music_plugin_host.dart'
    show LocalMusicPluginManager;
import 'package:material_ui/material_ui.dart';

import '../../helpers/fake_music_plugin_relay.dart';
import '../../helpers/popup_mining_target_overrides.dart';
import '../../helpers/pump_real_until.dart';
import '../../helpers/shortcut_scope.dart';
import '../../helpers/test_platform_services.dart';

/// 曲库「首页」（继续收听横排 + 最近添加卡片墙）的滚动位置只归用户：鼠标滚轮一路
/// 往下，位置不许自己往回走（用户：「首页滚动会回弹」）。
class _AppModel extends AppModel {
  _AppModel({
    required FushiDatabase db,
    required PreferencesRepository prefs,
    required Directory dir,
    FakeMusicPluginRelay? relay,
  }) : super(testPlatformServices()) {
    themeNotifier = _Theme();
    wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: dir);
    wireDatabaseForTesting(db);
    musicHost.wireMusicPluginManagerForTesting(
      LocalMusicPluginManager(
        ensureWritable: (String _) {},
        relay: relay,
        // 与生产同一处目录、同一份会话（MusicHost.musicPluginManager）。
        rootDir: Directory('${dir.path}/${MusicPluginLock.directory}'),
        sessionUnlocked: () => MediaLockSession.instance.isUnlocked,
        httpClientFactory: HttpClient.new,
        log: (_, _, _) {},
      ),
    );
  }

  LocalMusicPluginManager get localPlugins =>
      musicHost.musicPluginManager as LocalMusicPluginManager;
}

class _Theme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

const int _albumCount = 120;

Future<({FushiDatabase db, _AppModel app})> _pumpHome(
  WidgetTester tester, {
  bool focusNavigation = false,
  FakeMusicPluginRelay? relay,
  String? lockedPlugin,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(2560, 1440);
  addTearDown(tester.view.reset);
  final Directory dir = Directory.systemTemp.createTempSync('fushi_mhome_');
  addTearDown(() => dir.deleteSync(recursive: true));
  // 上锁标记在库文件旁边（[FushiDatabase.lockedMusicPluginIds]）：要它参与可见性的
  // 用例得开文件库。
  final FushiDatabase db = lockedPlugin == null
      ? FushiDatabase.forTesting(NativeDatabase.memory())
      : FushiDatabase.atFile('${dir.path}/fushi.db');
  addTearDown(db.close);
  late final _AppModel app;
  await tester.runAsync(() async {
    await db.writeMusicScanBatch(
      MusicScanBatchWrite(
        tracks: <MusicTracksCompanion>[
          for (int i = 0; i < _albumCount; i++)
            MusicTracksCompanion.insert(
              trackUid: 't$i',
              path: rootRegistry.toStored('/m/t$i.flac'),
              title: 'Song $i',
              albumUid: Value<String?>('al$i'),
              artistCredit: const Value<String?>('Singer'),
              fileMtimeAt: 1,
              fileSize: 1,
              addedAt: 1,
            ),
        ],
        albums: <MusicAlbumsCompanion>[
          for (int i = 0; i < _albumCount; i++)
            MusicAlbumsCompanion.insert(
              albumUid: 'al$i',
              title: 'Album $i',
              albumArtistCredit: const Value<String?>('Singer'),
              addedAt: _albumCount - i,
              updatedAt: 1,
            ),
        ],
        artists: <MusicArtistsCompanion>[
          for (int i = 0; i < _albumCount; i++)
            MusicArtistsCompanion.insert(
              artistUid: 'ar$i',
              name: 'Singer $i',
              addedAt: 1,
            ),
        ],
        credits: <MusicTrackCreditsCompanion>[
          for (int i = 0; i < _albumCount; i++)
            MusicTrackCreditsCompanion.insert(
              trackUid: 't$i',
              artistUid: 'ar$i',
              role: 'artist',
              creditName: 'Singer $i',
            ),
        ],
      ),
    );
    for (int i = 0; i < 10; i++) {
      await db.startMusicPlayEvent(trackUid: 't$i', startedAt: i + 1);
    }
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    app = _AppModel(db: db, prefs: prefs, dir: dir, relay: relay);
    if (lockedPlugin != null) {
      await app.localPlugins.setLocked(lockedPlugin, true);
    }
  });
  // 生产装配：管理器先于页面订阅会话（MusicHost.musicPluginManager）。
  final LocalMusicPluginManager manager = app.localPlugins;
  MediaLockSession.instance.unlocked.addListener(manager.sessionChanged);
  addTearDown(
    () => MediaLockSession.instance.unlocked.removeListener(
      manager.sessionChanged,
    ),
  );

  LocaleSettings.setLocale(AppLocale.en);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        appProvider.overrideWith((Ref ref) => app),
        ...popupMiningTargetTestOverrides(),
      ],
      child: TranslationProvider(
        child: withShortcutScope(
          MaterialApp(
            theme: ThemeData(useMaterial3: true),
            builder: (BuildContext context, Widget? child) =>
                SmoothWheelScrollScope(
                  child: FushiFocusRoot(
                    enabled: focusNavigation,
                    child: FushiFocusRing(
                      enabled: focusNavigation,
                      child: child!,
                    ),
                  ),
                ),
            home: const Scaffold(body: MusicLibraryPage()),
          ),
        ),
      ),
    ),
  );
  await _until(
    tester,
    () => find.text(t.music_section_home).hitTestable().evaluate().isNotEmpty,
    '分区页签出现',
  );
  // 入场动画走完再点：动画中途的页签点不准。
  await tester.pump(const Duration(seconds: 1));
  await tester.tap(find.text(t.music_section_home).hitTestable().first);
  await _until(
    tester,
    () =>
        find.byType(FushiCoverBlock).evaluate().isNotEmpty &&
        find.text(t.music_server_recently_added).evaluate().isNotEmpty,
    '首页快照到达、色块墙画出来',
  );
  // 切区淡出走完（旧分区的滚动视图离树）；只推进动画，走假时钟。
  await tester.pump(const Duration(seconds: 1));
  await tester.pump(const Duration(seconds: 1));
  return (db: db, app: app);
}

/// 等到 [done]（真 IO：数据库、插件目录），每轮顺带推进动画。播放条等可能有常驻
/// 动画，不用 pumpAndSettle。
Future<void> _until(WidgetTester tester, bool Function() done, String what) =>
    pumpRealUntil(
      tester,
      done,
      what: what,
      pumpStep: const Duration(milliseconds: 50),
    );

Future<void> _closePage(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

const String _renamedTitle = 'Renamed';

/// 屏上某张「最近添加」专辑的标题与 uid：改它的标题当探针，看得见页面何时换上了
/// 重读的快照（排序按 addedAt，改标题不挪位置）。
({String title, String uid}) _visibleAlbum(WidgetTester tester) {
  final String title = tester
      .widgetList<FushiCoverBlock>(find.byType(FushiCoverBlock).hitTestable())
      .map((FushiCoverBlock b) => b.title)
      .firstWhere((String t) => t.startsWith('Album '));
  return (title: title, uid: 'al${title.substring('Album '.length)}');
}

Future<void> _renameAlbum(FushiDatabase db, String uid) =>
    (db.update(db.musicAlbums)
          ..where(($MusicAlbumsTable t) => t.albumUid.equals(uid)))
        .write(const MusicAlbumsCompanion(title: Value<String>(_renamedTitle)));

Future<void> _untilRenamed(WidgetTester tester) => _until(
  tester,
  () => find
      .byWidgetPredicate(
        (Widget w) => w is FushiCoverBlock && w.title == _renamedTitle,
      )
      .evaluate()
      .isNotEmpty,
  '页面换上重读的快照',
);

ScrollPosition _position(WidgetTester tester) {
  final Finder scroller = find.byWidgetPredicate(
    (Widget w) =>
        w is Scrollable &&
        axisDirectionToAxis(w.axisDirection) == Axis.vertical,
  );
  return tester
      .stateList<ScrollableState>(scroller)
      .map((ScrollableState s) => s.position)
      .reduce(
        (ScrollPosition a, ScrollPosition b) =>
            a.maxScrollExtent >= b.maxScrollExtent ? a : b,
      );
}

/// 往下拨 [ticks] 档，逐帧记位置，返回最大的一次回退（逻辑 px，0 = 没有回退）。
Future<double> _wheelDown(WidgetTester tester, {required int ticks}) async {
  final ScrollPosition position = _position(tester);
  double last = position.pixels;
  double worst = 0;
  void sample() {
    final double back = last - position.pixels;
    if (back > worst) worst = back;
    last = position.pixels;
  }

  for (int i = 0; i < ticks; i++) {
    await tester.sendEventToBinding(
      const PointerScrollEvent(
        position: Offset(1280, 900),
        scrollDelta: Offset(0, 100),
      ),
    );
    for (int f = 0; f < 4; f++) {
      await tester.pump(const Duration(milliseconds: 16));
      sample();
    }
  }
  for (int f = 0; f < 60; f++) {
    await tester.pump(const Duration(milliseconds: 16));
    sample();
  }
  return worst;
}

/// 占住数据库，直到返回的回调被调用（放行时把专辑 [rename] 改名，供 [_untilRenamed]）：内存库一个微任务就读完，真机上重读要跨好几
/// 帧，「先撤内容再等数据」只有在读得慢时才看得见。
Future<VoidCallback> _holdDatabase(
  WidgetTester tester,
  FushiDatabase db, {
  String? rename,
}) async {
  final Completer<void> gate = Completer<void>();
  bool held = false;
  unawaited(
    db.transaction(() async {
      await db.customSelect('SELECT 1').get();
      held = true;
      await gate.future;
      if (rename != null) await _renameAlbum(db, rename);
    }),
  );
  await _until(tester, () => held, '事务占住数据库');
  return gate.complete;
}

/// 逐帧推几帧，有没有哪一帧整面墙都不在。
Future<bool> _blocksVanish(WidgetTester tester) async {
  bool vanished = false;
  for (int i = 0; i < 6; i++) {
    await tester.pump();
    vanished |= find.byType(FushiCoverBlock).evaluate().isEmpty;
  }
  return vanished;
}

void main() {
  tearDown(() {
    MediaLockSession.instance.resetForTest();
    // 进程级单例首次装配后就钉住那次的 AppModel（`??=`）：不清掉，下一个用例会去读
    // 已经关掉的库。
    InterconnectMusicCatalog.instance = null;
    InterconnectMusicHosts.instance = null;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
  });

  for (final bool focusNavigation in <bool>[false, true]) {
    testWidgets('滚轮往下滚不回弹（焦点导航 ${focusNavigation ? '开' : '关'}）', (
      WidgetTester tester,
    ) async {
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.alwaysTraditional;
      await _pumpHome(tester, focusNavigation: focusNavigation);
      if (focusNavigation) {
        // 从「继续收听」点回来：焦点停在主卡上，滚下去时主卡被回收。
        FushiFocusRoot.controllerOf(
          tester.element(find.byType(MusicLibraryPage)),
        ).requestById(const FushiFocusId('music-continue-hero'), reveal: false);
        await tester.pump();
      }
      final double worst = await _wheelDown(tester, ticks: 40);
      expect(worst, lessThan(1), reason: '往下滚时位置往回走了 $worst px');
      // 40 档 × 100 px，内容不够长时停在末尾。
      final ScrollPosition position = _position(tester);
      expect(position.maxScrollExtent, greaterThan(2000));
      expect(
        position.pixels,
        moreOrLessEquals(math.min(4000, position.maxScrollExtent), epsilon: 1),
      );
      await _closePage(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  }

  // BUG-7045：曲库各分区的页头曾经写死不随滚动收起（只有「推荐」会收）。
  for (final String Function() section in <String Function()>[
    () => t.music_section_home,
    () => t.music_section_songs,
    () => t.music_section_albums,
    () => t.music_section_artists,
  ]) {
    testWidgets('分区往下滚页头收起、内容铺到窗口顶，往回滚弹回：${section()}', (
      WidgetTester tester,
    ) async {
      await _pumpHome(tester);
      final Finder tab = find.text(section()).hitTestable();
      await tester.tap(tab.first);
      // 先等转场走完、上一个分区退场，[_position] 取到的才是这个分区的列表。
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await _until(
        tester,
        () => _position(tester).maxScrollExtent > 500,
        '分区列表画出来',
      );
      final FushiFloatingChromeController chrome =
          FushiFloatingChromeScope.maybeOf(tester.element(tab.first))!;
      final double tabsBottom = tester.getRect(tab.first).bottom;
      expect(chrome.visible, isTrue);
      final ScrollPosition position = _position(tester);
      final RenderBox viewport =
          position.context.notificationContext!.findRenderObject()!
              as RenderBox;
      // 视口占满整页、内容靠内边距让位：收起后顶上不留空带。
      expect(viewport.localToGlobal(Offset.zero).dy, 0);
      expect(
        MediaQuery.paddingOf(position.context.storageContext).top,
        greaterThanOrEqualTo(tabsBottom),
        reason: '静止时首行排在页签下面',
      );

      await _wheelDown(tester, ticks: 6);
      expect(chrome.visible, isFalse);
      expect(tab, findsNothing, reason: '页签随页头滑出');

      position.jumpTo(0);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(chrome.visible, isTrue);
      expect(tab, findsWidgets);
      await _closePage(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  }

  testWidgets('页头收起时曲库被清空：空态出现、页头弹回', (WidgetTester tester) async {
    final FushiDatabase db = (await _pumpHome(tester)).db;
    final FushiFloatingChromeController chrome =
        FushiFloatingChromeScope.maybeOf(
          tester.element(find.text(t.music_section_home).first),
        )!;
    await _wheelDown(tester, ticks: 6);
    expect(chrome.visible, isFalse);
    await tester.runAsync(
      () => db.transaction(() async {
        await db.delete(db.musicTracks).go();
        await db.delete(db.musicAlbums).go();
      }),
    );
    await _until(
      tester,
      () => find.text(t.music_library_empty).evaluate().isNotEmpty,
      '空态出现',
    );
    await tester.pump();
    expect(chrome.visible, isTrue);
    await _closePage(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('滚动途中曲库数据刷新（播放事件写库）位置不动', (WidgetTester tester) async {
    final FushiDatabase db = (await _pumpHome(
      tester,
      focusNavigation: false,
    )).db;
    await _wheelDown(tester, ticks: 15);
    final double before = _position(tester).pixels;
    expect(before, greaterThan(1000));
    final String album = _visibleAlbum(tester).uid;
    await tester.runAsync(
      () => db.transaction(() async {
        await db.startMusicPlayEvent(trackUid: 't50', startedAt: 99);
        await _renameAlbum(db, album);
      }),
    );
    await _untilRenamed(tester);
    expect(_position(tester).pixels, before);
    await _closePage(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('插件目录变化（装卸 / 中继上下线）时内容不撤下、位置不弹回顶部', (WidgetTester tester) async {
    final (:FushiDatabase db, :_AppModel app) = await _pumpHome(
      tester,
      focusNavigation: false,
    );
    await _wheelDown(tester, ticks: 15);
    final double before = _position(tester).pixels;
    expect(before, greaterThan(1000));

    // 没有任何来源上锁：发一次 changes（中继 host 上下线、调用失败都走它）。
    final VoidCallback release = await _holdDatabase(
      tester,
      db,
      rename: _visibleAlbum(tester).uid,
    );
    app.musicHost.musicPluginManager.sessionChanged();
    expect(await _blocksVanish(tester), isFalse, reason: '旧内容不该先撤下');
    release();
    expect(_position(tester).pixels, before);
    await _untilRenamed(tester);
    expect(_position(tester).pixels, before);
    await _closePage(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('已有来源上着锁：中继目录变化同样不撤内容', (WidgetTester tester) async {
    final FakeMusicPluginRelay relay = FakeMusicPluginRelay();
    final FushiDatabase db = (await _pumpHome(
      tester,
      relay: relay,
      lockedPlugin: 'demo-plugin',
    )).db;
    await _wheelDown(tester, ticks: 15);
    final double before = _position(tester).pixels;
    expect(before, greaterThan(1000));
    final VoidCallback release = await _holdDatabase(
      tester,
      db,
      rename: _visibleAlbum(tester).uid,
    );
    relay.controller.add(null);
    expect(await _blocksVanish(tester), isFalse, reason: '锁没有变化');
    release();
    await _untilRenamed(tester);
    expect(_position(tester).pixels, before);
    await _closePage(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  // 重新隐藏时配对设备可能连不上，来源的重读要等目录请求超时：旧来源不能留到那时。
  for (final bool search in <bool>[false, true]) {
    testWidgets('重新隐藏上锁内容：上锁插件下一帧就从${search ? '搜索来源' : '推荐'}撤下，不等中继目录', (
      WidgetTester tester,
    ) async {
      MediaLockSession.instance.unlock();
      final FakeMusicPluginRelay relay = FakeMusicPluginRelay(
        plugins: <MusicPluginRelayedPlugin>[
          fakeRelayedMusicPlugin('locked-one'),
          if (search) fakeRelayedMusicPlugin('open-one'),
        ],
      );
      final _AppModel app = (await _pumpHome(tester, relay: relay)).app;
      final Finder recommend = find.text(t.music_section_recommend);
      await tester.tap(
        find.byKey(const ValueKey<String>('music-library-online-tab')),
      );
      await _until(
        tester,
        () => recommend.evaluate().isNotEmpty,
        '中继插件列进来源，「推荐」页签出现',
      );
      await tester.pump(const Duration(seconds: 1));
      // 停在推荐页上重新隐藏：页签与内容一起退回曲库。
      if (!search) await tester.tap(recommend.hitTestable().first);
      await tester.pump(const Duration(seconds: 1));
      Finder chip(String id) =>
          find.byKey(ValueKey<String>('music-search-source-$id'));
      if (search) {
        await tester.tap(
          find.byKey(const ValueKey<String>('music_open_search')),
        );
        final Finder field = find.byKey(
          const ValueKey<String>('music-search-page-field'),
        );
        await _until(tester, () => field.evaluate().isNotEmpty, '搜索页打开');
        await tester.enterText(
          find.descendant(of: field, matching: find.byType(EditableText)),
          'x',
        );
        await _until(
          tester,
          () =>
              chip('locked-one').evaluate().isNotEmpty &&
              chip('open-one').evaluate().isNotEmpty,
          '搜索来源列出两个插件',
        );
      }
      await tester.runAsync(
        () => app.localPlugins.setLocked('locked-one', true),
      );
      await tester.pump();
      final Finder shown = search ? chip('locked-one') : recommend;
      expect(shown, findsWidgets, reason: '会话解锁着，上锁的照常显示');

      relay.gate = Completer<void>();
      MediaLockSession.instance.relock();
      await tester.pump();
      expect(shown, findsNothing, reason: '目录还没取回来，上锁的来源已经不在');
      if (search) expect(chip('open-one'), findsOneWidget);
      relay.gate!.complete();
      await tester.pump();
      expect(shown, findsNothing);
      await _closePage(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  }

  testWidgets('来源刚上锁时旧内容立即撤下', (WidgetTester tester) async {
    final (:FushiDatabase db, :_AppModel app) = await _pumpHome(
      tester,
      focusNavigation: false,
    );
    final VoidCallback release = await _holdDatabase(tester, db);
    expect(find.byType(FushiCoverBlock), findsWidgets);
    await tester.runAsync(
      () => app.localPlugins.setLocked('demo-plugin', true),
    );
    expect(await _blocksVanish(tester), isTrue, reason: '上锁的内容要先撤下再重读');
    release();
    await _until(
      tester,
      () => find.byType(FushiCoverBlock).evaluate().isNotEmpty,
      '重读完内容回来',
    );
    await _closePage(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('「继续收听」与「最近添加」是同一种区块标题', (WidgetTester tester) async {
    await _pumpHome(tester, focusNavigation: false);
    for (final String title in <String>[
      t.music_continue_listening,
      t.music_server_recently_added,
    ]) {
      expect(
        find.widgetWithText(FushiBlockSectionTitle, title),
        findsOneWidget,
        reason: title,
      );
    }
    await _closePage(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
