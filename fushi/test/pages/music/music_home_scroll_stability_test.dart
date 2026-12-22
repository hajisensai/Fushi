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
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/music/music_library_page.dart';
import 'package:fushi/src/utils/components/fushi_continue_blocks.dart'
    show FushiBlockSectionTitle;
import 'package:fushi/src/utils/components/fushi_cover_block.dart';
import 'package:fushi/src/utils/components/fushi_focus_ring.dart';
import 'package:fushi/src/utils/misc/smooth_wheel_scroll.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_music/fushi_music.dart' show MusicPluginManager;
import 'package:material_ui/material_ui.dart';

import '../../helpers/popup_mining_target_overrides.dart';
import '../../helpers/shortcut_scope.dart';
import '../../helpers/test_platform_services.dart';

/// 曲库「首页」（继续收听横排 + 最近添加卡片墙）的滚动位置只归用户：鼠标滚轮一路
/// 往下，位置不许自己往回走（用户：「首页滚动会回弹」）。
class _AppModel extends AppModel {
  _AppModel({
    required FushiDatabase db,
    required PreferencesRepository prefs,
    required Directory dir,
  }) : super(testPlatformServices()) {
    themeNotifier = _Theme();
    wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: dir);
    wireDatabaseForTesting(db);
    musicHost.wireMusicPluginManagerForTesting(
      MusicPluginManager(
        ensureWritable: (String _) {},
        rootDir: Directory('${dir.path}/no-plugins'),
        httpClientFactory: HttpClient.new,
        log: (_, _, _) {},
      ),
    );
  }
}

class _Theme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

const int _albumCount = 120;

Future<({FushiDatabase db, _AppModel app})> _pumpHome(
  WidgetTester tester, {
  required bool focusNavigation,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(2560, 1440);
  addTearDown(tester.view.reset);
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final Directory dir = Directory.systemTemp.createTempSync('fushi_mhome_');
  addTearDown(() => dir.deleteSync(recursive: true));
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
        artists: const <MusicArtistsCompanion>[],
        credits: const <MusicTrackCreditsCompanion>[],
      ),
    );
    for (int i = 0; i < 10; i++) {
      await db.startMusicPlayEvent(trackUid: 't$i', startedAt: i + 1);
    }
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    app = _AppModel(db: db, prefs: prefs, dir: dir);
  });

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
  await _settle(tester);
  await tester.tap(find.text(t.music_section_home).first);
  await _settle(tester);
  return (db: db, app: app);
}

/// 让真 IO（数据库）落地并走完动画；播放条等可能有常驻动画，不用 pumpAndSettle。
Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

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

/// 占住数据库，直到返回的回调被调用：内存库一个微任务就读完，真机上重读要跨好几
/// 帧，「先撤内容再等数据」只有在读得慢时才看得见。
Future<VoidCallback> _holdDatabase(
  WidgetTester tester,
  FushiDatabase db,
) async {
  final Completer<void> gate = Completer<void>();
  bool held = false;
  unawaited(
    db.transaction(() async {
      await db.customSelect('SELECT 1').get();
      held = true;
      await gate.future;
    }),
  );
  for (int i = 0; i < 20 && !held; i++) {
    await tester.pump(const Duration(milliseconds: 1));
  }
  expect(held, isTrue);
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
      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  }

  testWidgets('滚动途中曲库数据刷新（播放事件写库）位置不动', (WidgetTester tester) async {
    final FushiDatabase db = (await _pumpHome(
      tester,
      focusNavigation: false,
    )).db;
    await _wheelDown(tester, ticks: 15);
    final double before = _position(tester).pixels;
    expect(before, greaterThan(1000));
    await tester.runAsync(
      () => db.startMusicPlayEvent(trackUid: 't50', startedAt: 99),
    );
    await _settle(tester);
    expect(_position(tester).pixels, before);
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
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
    final VoidCallback release = await _holdDatabase(tester, db);
    app.musicHost.musicPluginManager.sessionChanged();
    expect(await _blocksVanish(tester), isFalse, reason: '旧内容不该先撤下');
    release();
    expect(_position(tester).pixels, before);
    await _settle(tester);
    expect(_position(tester).pixels, before);
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('来源刚上锁时旧内容立即撤下', (WidgetTester tester) async {
    final (:FushiDatabase db, :_AppModel app) = await _pumpHome(
      tester,
      focusNavigation: false,
    );
    final VoidCallback release = await _holdDatabase(tester, db);
    expect(find.byType(FushiCoverBlock), findsWidgets);
    await tester.runAsync(
      () => app.musicHost.musicPluginManager.setLocked('demo-plugin', true),
    );
    expect(await _blocksVanish(tester), isTrue, reason: '上锁的内容要先撤下再重读');
    release();
    await _settle(tester);
    expect(find.byType(FushiCoverBlock), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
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
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
