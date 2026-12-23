import 'dart:io';

import 'package:fushi/src/stats/stat_window.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fushi/src/media/banner/banner_picker_sheet.dart'
    show BannerPickerSheet;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_draft.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_merge.dart';
import 'package:fushi_engine/mining/metadata/galgame_metadata_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/galgame_detail_page.dart';
import 'package:fushi/src/pages/implementations/stat_charts.dart';
import 'package:fushi/src/pages/implementations/stat_shared.dart'
    show formatStatTime;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart'
    show FushiSelectableText;
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

import '../helpers/test_platform_services.dart';

StatCalendar _kCal = const StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.monday,
);

/// galgame 详情页守卫（契约 §4.2）：三个 tab 渲染 + 统计 KPI 由会话事实表现算。
void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<AppModel> buildModel({bool withSessions = true}) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final PreferencesRepository prefsRepo = PreferencesRepository(db);
    await prefsRepo.loadFromDb();
    final Directory tmpDir = Directory.systemTemp.createTempSync(
      'fushi_game_detail_',
    );
    addTearDown(() {
      try {
        tmpDir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final AppModel appModel = AppModel(testPlatformServices())
      ..wireLocalAudioForTesting(
        prefsRepo: prefsRepo,
        databaseDirectory: tmpDir,
      )
      ..wireDatabaseForTesting(db);

    await appModel.setGalgames(<GalgameEntry>[
      GalgameEntry(
        id: 'g1',
        name: 'alpha',
        exePath: r'Z:\a\alpha.exe',
        workdir: r'Z:\a',
        addedAt: DateTime(2026, 1, 1),
        playStatus: GalgamePlayStatus.playing,
        customData: const GalgameCustomData(userRating: 9),
      ),
    ]);
    await appModel.galgameRepo.saveScrapeResult(
      gameId: 'g1',
      source: GalgameMetadataSource.bgm,
      draft: const GalgameMetadataDraft(
        name: 'alpha',
        nameCn: '阿尔法物语',
        summary: '这是简介。',
        aliases: <String>['アルファ'],
        tags: <String>['学园'],
        developer: 'Studio A',
        releaseDate: '2024-03-15',
        score: 8.4,
        externalId: '4885',
      ),
      primarySource: 'bgm',
    );
    if (withSessions) {
      // 两条会话：60s + 300s，最后一次结束于 2026-07-02。
      await db.insertGalgameSession(
        gameId: 'g1',
        startMs: DateTime(2026, 7, 1, 20).millisecondsSinceEpoch,
        endMs: DateTime(2026, 7, 1, 21).millisecondsSinceEpoch,
        durationSeconds: 3600,
      );
      await db.insertGalgameSession(
        gameId: 'g1',
        startMs: DateTime(2026, 7, 2, 20).millisecondsSinceEpoch,
        endMs: DateTime(2026, 7, 2, 20, 30).millisecondsSinceEpoch,
        durationSeconds: 1800,
      );
      await appModel.galgameRepo.load();
    }
    return appModel;
  }

  /// 编辑 tab 的字段定位：按 key 而不是按标签文案（文案随 17 语言翻译漂移）。
  Finder editField(String fieldKey) => find.descendant(
    of: find.byKey(ValueKey<String>('galgame-edit-$fieldKey')),
    matching: find.byType(EditableText),
  );

  /// 重设计外壳下页签内容接在 hero 下面、与 hero 同一条滚动（海报面板版式，
  /// 不再是各 tab 自滚的 ListView）：按整页滚动容器定位。
  final Finder pageScroll = find.byKey(
    const ValueKey<String>('media-poster-detail-scroll'),
  );

  /// 把 [finder] 滚进视口再操作（tab 内容不懒建，「找得到」不等于「在屏上」）。
  Future<void> revealInPage(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }

  Future<void> pumpPage(
    WidgetTester tester,
    AppModel appModel, {
    int initialTab = 0,
  }) async {
    // 海报面板版式下 tab 内容排在高大的 hero 下面（同一条滚动），默认 800×600
    // 的视口装不下 hero + 页签内容；用一块高视口让断言看得到 tab 内容。
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();
    FushiToast.navigatorKey = navKey;
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((_) => appModel)],
        child: TranslationProvider(
          child: MaterialApp(
            navigatorKey: navKey,
            home: GalgameDetailPage(gameId: 'g1', initialTab: initialTab),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('头部显示合并后的元数据，统计 tab 的 KPI 由会话现算', (WidgetTester tester) async {
    await pumpPage(tester, await buildModel());

    // 头部：中文名优先 + 开发商 + 站点评分 + 我的评分。
    expect(find.text('阿尔法物语'), findsWidgets);
    expect(find.textContaining('Studio A'), findsOneWidget);
    expect(find.textContaining('8.4'), findsOneWidget);
    expect(find.textContaining('9.0'), findsOneWidget);

    // KPI：累计 5400 秒 = 1h30m、2 次。
    expect(find.text(t.game_stat_total_time), findsOneWidget);
    // 累计时长同时出现在 hero 信息胶囊与 KPI 格。
    expect(find.text(formatStatTime(5400 * 1000)), findsNWidgets(2));
    expect(find.text(t.game_stat_sessions), findsOneWidget);
    expect(find.text('2'), findsOneWidget);

    // 会话块的平均时长：5400 / 2 = 45 分钟。
    expect(
      find.text(t.game_stat_session_average(time: formatStatTime(2700 * 1000))),
      findsOneWidget,
    );
    // 总时长块里是每日时长柱（设计稿 GA8），默认近 14 天。
    final Finder bars = find.byWidgetPredicate(
      (Widget w) => w is CustomPaint && w.painter is StatBarChartPainter,
    );
    expect(bars, findsOneWidget);
    expect(
      (tester.widget<CustomPaint>(bars).painter! as StatBarChartPainter)
          .data
          .length,
      14,
    );

    // 会话列表按日分组（新 → 旧），日头带当日合计与次数；每条仍可单独删除。
    await tester.drag(pageScroll, const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('galgame_session_day_2026-07-02')),
      findsOneWidget,
    );
    expect(
      find.text(
        '2026-07-01 · ${formatStatTime(3600 * 1000)} · '
        '${t.stat_sessions_count(n: 1)}',
      ),
      findsOneWidget,
    );
    expect(
      tester
          .getTopLeft(
            find.byKey(
              const ValueKey<String>('galgame_session_day_2026-07-02'),
            ),
          )
          .dy,
      lessThan(
        tester
            .getTopLeft(
              find.byKey(
                const ValueKey<String>('galgame_session_day_2026-07-01'),
              ),
            )
            .dy,
      ),
    );
    expect(find.byIcon(FushiIcons.delete), findsNWidgets(2));
  });

  test('groupGalgameSessionsByDay：按日期新 → 旧分组、组内新 → 旧、合计秒数', () {
    GalgameSessionRow row(int id, String day, int hour, int seconds) =>
        GalgameSessionRow(
          id: id,
          gameId: 'g1',
          startMs:
              DateTime.parse('${day}T00:00:00').millisecondsSinceEpoch +
              hour * 3600000,
          endMs:
              DateTime.parse('${day}T00:00:00').millisecondsSinceEpoch +
              hour * 3600000 +
              seconds * 1000,
          durationSeconds: seconds,
          dateKey: day,
          profileId: 1,
          gameTitle: '',
          deviceId: '',
        );
    final List<GalgameSessionDay> days = groupGalgameSessionsByDay(
      <GalgameSessionRow>[
        row(1, '2026-07-01', 9, 600),
        row(2, '2026-07-03', 8, 60),
        row(3, '2026-07-01', 20, 1200),
      ],
    );
    expect(days.map((GalgameSessionDay d) => d.dateKey).toList(), <String>[
      '2026-07-03',
      '2026-07-01',
    ]);
    expect(days[1].sessions.map((GalgameSessionRow r) => r.id).toList(), <int>[
      3,
      1,
    ]);
    expect(days[1].totalSeconds, 1800);
    expect(groupGalgameSessionsByDay(const <GalgameSessionRow>[]), isEmpty);
  });

  testWidgets('无会话时给空态而不是崩', (WidgetTester tester) async {
    await pumpPage(tester, await buildModel(withSessions: false));
    expect(find.text(t.game_never_played), findsOneWidget);
    await tester.drag(pageScroll, const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.text(t.game_stat_no_sessions), findsOneWidget);
  });

  testWidgets('简介 tab 展示 summary / 别名 / 发行日', (WidgetTester tester) async {
    await pumpPage(tester, await buildModel(), initialTab: 1);
    // 紧凑 hero 也垫一份折叠简介（galgame-hero-summary），这里只认简介 tab 那份。
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('galgame-summary-text')),
        matching: find.text('这是简介。'),
      ),
      findsOneWidget,
    );
    expect(find.text(t.game_summary_aliases), findsOneWidget);
    expect(find.text('アルファ'), findsOneWidget);
    // 简介与资料值可选择复制（反馈 2DmrXg-wtD）。
    // 键挂在设计系统包装 FushiSelectableText 上，可选择的 SDK SelectableText 在它里面。
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('galgame-summary-text')),
        matching: find.byWidgetPredicate(
          (Widget w) => w is SelectableText && w.data == '这是简介。',
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (Widget w) => w is SelectableText && w.data == 'アルファ',
      ),
      findsOneWidget,
    );
    // Hero 标题 / 开发商与资料网格文本值同样可选择复制（反馈 2DmrXg-wtD 补漏）。
    // 键挂在设计系统包装 FushiSelectableText 上（它里面是 SDK SelectableText）。
    final FushiSelectableText heroTitle = tester.widget<FushiSelectableText>(
      find.byKey(const ValueKey<String>('galgame-hero-title')),
    );
    expect(heroTitle.data, isNotEmpty);
    expect(
      tester
          .widget<FushiSelectableText>(
            find.byKey(const ValueKey<String>('galgame-hero-developer')),
          )
          .data,
      'Studio A',
    );
    expect(
      find.byWidgetPredicate(
        (Widget w) => w is SelectableText && w.data == '2026-01-01',
      ),
      findsOneWidget,
    );
    // 发行日标签现在同时出现在常驻头部的元信息网格与简介 tab（富头部改造后），
    // 故断言放宽为 findsWidgets（原为 findsOneWidget）。
    expect(find.text(t.game_summary_release_date), findsWidgets);
    expect(find.text('2024-03-15'), findsWidgets);
  });

  testWidgets('编辑 tab 保存写穿覆盖层与 exe 路径', (WidgetTester tester) async {
    final AppModel appModel = await buildModel();
    await pumpPage(tester, appModel, initialTab: 2);

    expect(find.text(t.game_edit_save), findsOneWidget);
    expect(find.text(t.game_scrape), findsOneWidget);

    await revealInPage(tester, editField('name'));
    await tester.enterText(editField('name'), '我的名字');
    await revealInPage(
      tester,
      find.byKey(const ValueKey<String>('galgame-edit-exePath')),
    );
    await tester.enterText(editField('exePath'), r'Z:\a\new.exe');
    await revealInPage(tester, find.text(t.game_edit_save));
    await tester.tap(find.text(t.game_edit_save));
    await tester.pumpAndSettle();

    final GalgameEntry saved = appModel.galgameRepo.byId('g1')!;
    expect(saved.displayName, '我的名字');
    expect(saved.exePath, r'Z:\a\new.exe');
    // 我的评分是覆盖层里的既有值，保存不能把它抹掉。
    expect(saved.userRating, 9);
    await tester.pump(const Duration(seconds: 4)); // 放掉桌面 toast 计时器
  });

  // `_save()` 是**逐字段重建** GalgameEntry 而不是 copyWith：任何新增列漏写进那份
  // 字面量，就会在每次保存时被静默清空（workdir 这种「存了但从不用」的字段藏得住，
  // launchArgs 会直接让游戏参数消失）。这条守卫钉住「保存一次不丢字段」。
  testWidgets('编辑 tab 能写入启动参数，且保存不丢既有字段', (WidgetTester tester) async {
    final AppModel appModel = await buildModel();
    await pumpPage(tester, appModel, initialTab: 2);

    await revealInPage(
      tester,
      find.byKey(const ValueKey<String>('galgame-edit-launchArgs')),
    );
    await tester.enterText(
      editField('launchArgs'),
      r'-windowed --save="Z:\My Saves"',
    );
    await revealInPage(tester, find.text(t.game_edit_save));
    await tester.tap(find.text(t.game_edit_save));
    await tester.pumpAndSettle();

    final GalgameEntry saved = appModel.galgameRepo.byId('g1')!;
    expect(saved.launchArgs, r'-windowed --save="Z:\My Saves"');
    // 原样存的一行，拆出来才是 argv（injector 侧一个 token 一个 --arg）。
    expect(saved.launchArgumentTokens, <String>[
      '-windowed',
      r'--save=Z:\My Saves',
    ]);
    // 逐字段重建的其余字段一个都不能丢。
    expect(saved.exePath, r'Z:\a\alpha.exe');
    expect(saved.workdir, r'Z:\a');
    expect(saved.userRating, 9);
    expect(saved.playStatus, GalgamePlayStatus.playing);
    expect(saved.releaseDate, '2024-03-15');
    await tester.pump(const Duration(seconds: 4)); // 放掉桌面 toast 计时器
  });

  // 没配启动参数的老游戏：保存一轮后仍是空串（= 启动命令行与旧版逐字节相同）。
  testWidgets('未配置启动参数的游戏保存后仍为空串', (WidgetTester tester) async {
    final AppModel appModel = await buildModel();
    await pumpPage(tester, appModel, initialTab: 2);

    await revealInPage(tester, editField('name'));
    await tester.enterText(editField('name'), 'x');
    await revealInPage(tester, find.text(t.game_edit_save));
    await tester.tap(find.text(t.game_edit_save));
    await tester.pumpAndSettle();

    final GalgameEntry saved = appModel.galgameRepo.byId('g1')!;
    expect(saved.launchArgs, '');
    expect(saved.launchArgumentTokens, <String>[]);
    await tester.pump(const Duration(seconds: 4)); // 放掉桌面 toast 计时器
  });

  // 终审疑点：编辑 tab 保存用页面打开时的 playStatus 整行覆写，会不会把「玩过」的
  // completedAt 改写成保存时刻？真实路径上不会：保存携带的状态与库内一致（玩过 → 玩过），
  // DB 层唯一判据 resolveGalgameCompletedAt 保持原值。这条钉住真实调用路径。
  testWidgets('编辑 tab 保存「玩过」的游戏不改写完成时刻', (WidgetTester tester) async {
    final AppModel appModel = await buildModel();
    final int doneAt = DateTime(2026, 7, 3, 21).millisecondsSinceEpoch;
    await appModel.database.setGalgamePlayStatus('g1', 2, now: doneAt);
    await appModel.galgameRepo.load();
    await pumpPage(tester, appModel, initialTab: 2);

    await revealInPage(tester, editField('name'));
    await tester.enterText(editField('name'), '改个名');
    await revealInPage(tester, find.text(t.game_edit_save));
    await tester.tap(find.text(t.game_edit_save));
    await tester.pumpAndSettle();

    final GalgameRow row = (await appModel.database.getGalgame('g1'))!;
    expect(row.playStatus, 2);
    expect(row.completedAt, doneAt);
    expect(appModel.galgameRepo.byId('g1')!.displayName, '改个名');
    await tester.pump(const Duration(seconds: 4)); // 放掉桌面 toast 计时器
  });

  testWidgets('编辑 tab 拒绝半截发行日', (WidgetTester tester) async {
    final AppModel appModel = await buildModel();
    await pumpPage(tester, appModel, initialTab: 2);

    await revealInPage(
      tester,
      find.byKey(const ValueKey<String>('galgame-edit-releaseDate')),
    );
    await tester.enterText(editField('releaseDate'), '2024');
    await revealInPage(tester, find.text(t.game_edit_save));
    await tester.tap(find.text(t.game_edit_save));
    await tester.pumpAndSettle();

    // 拒绝写入：发行日仍是刮削来的完整日期。
    expect(appModel.galgameRepo.byId('g1')!.releaseDate, '2024-03-15');
    await tester.pump(const Duration(seconds: 4)); // 放掉桌面 toast 计时器
  });

  test('buildGalgameRangeChartData 铺满区间且缺省天为 0', () {
    final List<StatDayData> data = buildGalgameRangeChartData(
      StatWindow(DateTime(2026, 7, 7), _kCal),
      7,
      <String, int>{'2026-07-05': 120},
    );
    expect(data.length, 7);
    expect(data.first.dateKey, '2026-07-01');
    expect(data.last.dateKey, '2026-07-07');
    expect(data[4].ms, 120 * 1000); // 2026-07-05 是第 5 个点（index 4）
    expect(data[0].ms, 0);
  });

  test('buildGalgameRangeChartData 按统计日切：重置整点 > 0 时凌晨仍属前一天（BUG-5700）', () {
    final int savedResetHour = _kCal.dayResetHour;
    _kCal = StatCalendar(dayResetHour: 4, weekStartDay: _kCal.weekStartDay);
    addTearDown(
      () => _kCal = StatCalendar(
        dayResetHour: savedResetHour,
        weekStartDay: _kCal.weekStartDay,
      ),
    );
    final List<StatDayData> data = buildGalgameRangeChartData(
      StatWindow(DateTime(2026, 7, 7, 2), _kCal),
      7,
      <String, int>{'2026-07-06': 90},
    );
    expect(data.first.dateKey, '2026-06-30');
    expect(data.last.dateKey, '2026-07-06');
    expect(data.last.ms, 90 * 1000);
  });

  test('parseGalgameTagInput / parseGalgameRating 纯函数', () {
    expect(parseGalgameTagInput(' a, b，b、c '), <String>['a', 'b', 'c']);
    expect(parseGalgameTagInput('   '), isEmpty);
    expect(parseGalgameRating(''), isNull);
    expect(parseGalgameRating('abc'), isNull);
    expect(parseGalgameRating('8.5'), 8.5);
    expect(parseGalgameRating('99'), 10);
    expect(parseGalgameRating('-3'), 0);
  });

  testWidgets('「⋯ › 横幅…」打开横幅面板（游戏横版背景，用户选的上来源锁）', (WidgetTester tester) async {
    await pumpPage(tester, await buildModel(withSessions: false));
    Finder entry = find.byTooltip(t.media_banner_action);
    if (entry.evaluate().isEmpty) {
      await tester.tap(
        find.byKey(const ValueKey<String>('galgame_detail_more')),
      );
      await tester.pumpAndSettle();
      entry = find.text(t.media_banner_action);
    }
    expect(entry, findsOneWidget);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.byType(BannerPickerSheet), findsOneWidget);
    expect(find.text(t.media_banner_title), findsWidgets);
    // 游戏没有「游戏中」分段。
    expect(find.text(t.media_banner_source_from_book), findsNothing);
  });
}
