// 设置 › 音乐 › 歌词重写（设计稿 feedback_1210_design/lyrics_settings.html，用户 2026-12-10
// 拍板）：一页四个页签 + 实时预览、新增字号 / 对齐 / 非当前行三态 / 逐字高亮、歌词页
// 快捷面板是同一份 schema 的投影、偏移挪进面板。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/pages/implementations/music/music_side_panel.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_display_options.dart'
    show kMusicLyricsFontScaleMax;
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_lyrics_view.dart';
import 'package:fushi/src/media/music/music_lyrics_backdrop_image.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/shared/library_section_tabs.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_backdrop.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_display_sheet.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_settings_preview.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_kit_core.dart'
    show SettingsSectionJumpBar;
import 'package:fushi/src/settings/settings_renderer.dart';
import 'package:fushi/src/settings/settings_schema_music_lyrics.dart';
import 'package:fushi/src/settings/settings_search.dart';
import 'package:fushi/src/utils/components/fushi_m3e_player.dart'
    show FushiPlaybackClock;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/video_quick_settings_harness.dart';

class _FixedClock implements FushiPlaybackClock {
  const _FixedClock(this.ms);

  final int ms;

  @override
  Duration get position => Duration(milliseconds: ms);

  @override
  Duration get duration => const Duration(seconds: 16);
}

Future<PreferencesRepository> _prefs() async {
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final PreferencesRepository repo = PreferencesRepository(db);
  await repo.loadFromDb();
  return repo;
}

SettingsItem _item(String id) {
  for (final SettingsSection s in buildMusicLyricsDestination().sections) {
    for (final SettingsItem i in s.items) {
      if (i.id == id) return i;
    }
  }
  throw StateError('no item $id');
}

/// 渲染歌词设置页（经设置渲染器的推入详情页，与真实设置页同一条路）。
Future<VideoSheetHarness> _pumpSettingsPage(
  WidgetTester tester, {
  required Size size,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final VideoSheetHarness harness =
      await tester.runAsync(VideoSheetHarness.create) as VideoSheetHarness;
  addTearDown(() => tester.runAsync(harness.dispose));
  await tester.pumpWidget(
    harness.scope(
      child: MaterialApp(
        home: Consumer(
          builder: (BuildContext context, WidgetRef ref, Widget? _) =>
              resolveSettingsRenderer(context).buildDetailPage(
                settingsContext: SettingsContext(
                  context: context,
                  ref: ref,
                  readerSource: ReaderFushiSource.instance,
                  refresh: () {},
                ),
                destination: buildMusicLyricsDestination(),
              ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 600));
  return harness;
}

void main() {
  test(
    'line sweep is independent of syllable highlight and survives reload',
    () async {
      final PreferencesRepository prefs = await _prefs();
      final MusicPreferences musicPrefs = MusicPreferences(prefs);
      expect(musicPrefs.musicLyricsLineSweep, isTrue);
      await musicPrefs.setMusicLyricsLineSweep(false);
      await prefs.loadFromDb();
      expect(musicPrefs.musicLyricsDisplay.lineLevelSweep, isFalse);
      expect(musicPrefs.musicLyricsDisplay.syllableHighlight, isTrue);
      expect(
        const KaraokeLyricsAppearance()
            .withDisplay(musicPrefs.musicLyricsDisplay)
            .lineLevelSweep,
        isFalse,
      );
      expect(
        (_item('music.lyrics_line_sweep') as SettingsSwitchItem).defaultValue,
        isTrue,
      );
    },
  );

  group('偏好：非当前行三态取代旧布尔（旧值兼容读取）', () {
    test('新键没有行时按旧布尔读：false = 清晰，缺省 = 模糊', () async {
      final PreferencesRepository repo = await _prefs();
      final MusicPreferences music = MusicPreferences(repo);
      expect(music.musicLyricsInactiveLines, KaraokeInactiveLines.blur);
      await repo.setPref('music_lyrics_blur_inactive', false);
      expect(music.musicLyricsInactiveLines, KaraokeInactiveLines.clear);
      await repo.setPref('music_lyrics_blur_inactive', true);
      expect(music.musicLyricsInactiveLines, KaraokeInactiveLines.blur);
    });

    test('写过新键就以新键为准，旧键不再被写', () async {
      final PreferencesRepository repo = await _prefs();
      final MusicPreferences music = MusicPreferences(repo);
      await repo.setPref('music_lyrics_blur_inactive', false);
      await music.setMusicLyricsInactiveLines(KaraokeInactiveLines.hidden);
      expect(music.musicLyricsInactiveLines, KaraokeInactiveLines.hidden);
      expect(repo.getPref('music_lyrics_inactive_lines'), 'hidden');
      expect(repo.getPref('music_lyrics_blur_inactive'), false);
      await music.setMusicLyricsInactiveLines(KaraokeInactiveLines.blur);
      expect(music.musicLyricsInactiveLines, KaraokeInactiveLines.blur);
    });

    test('字号 / 对齐 / 逐字高亮进同一份显示快照，字号规整进范围', () async {
      final PreferencesRepository repo = await _prefs();
      final MusicPreferences music = MusicPreferences(repo);
      expect(music.musicLyricsDisplay, const KaraokeLyricsDisplay());
      await music.setMusicLyricsFontScale(1.3);
      await music.setMusicLyricsAlign(KaraokeLyricsAlign.center);
      await music.setMusicLyricsSyllableHighlight(false);
      await music.setMusicLyricsShowRuby(false);
      expect(
        music.musicLyricsDisplay,
        const KaraokeLyricsDisplay(
          fontScale: 1.3,
          align: KaraokeLyricsAlign.center,
          syllableHighlight: false,
          showRuby: false,
        ),
      );
      await music.setMusicLyricsFontScale(9);
      expect(music.musicLyricsFontScale, kMusicLyricsFontScaleMax);
    });
  });

  test('withDisplay：字号按倍数缩放各布局的基准，其余取偏好，布局自己的取值保留', () {
    const KaraokeLyricsAppearance base = KaraokeLyricsAppearance(
      fontSize: 34,
      activeColor: Color(0xFF112233),
      anchor: 1 / 3,
    );
    final KaraokeLyricsAppearance a = base.withDisplay(
      const KaraokeLyricsDisplay(
        fontScale: 1.5,
        align: KaraokeLyricsAlign.center,
        inactiveLines: KaraokeInactiveLines.hidden,
        syllableHighlight: false,
        showTranslation: false,
      ),
    );
    expect(a.fontSize, 51);
    expect(a.align, KaraokeLyricsAlign.center);
    expect(a.inactiveLines, KaraokeInactiveLines.hidden);
    expect(a.blurInactive, isFalse);
    expect(a.syllableHighlight, isFalse);
    expect(a.showTranslation, isFalse);
    expect(a.showRomanization, isTrue);
    expect(a.activeColor, const Color(0xFF112233));
    expect(a.anchor, 1 / 3);
  });

  group('歌词视图消费非当前行三态', () {
    Future<void> pumpView(WidgetTester tester, KaraokeInactiveLines mode) {
      return tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 600,
            height: 500,
            child: KaraokeLyricsView(
              timeline: musicLyricsSampleTimeline(),
              // 第二句中段：第 1 行是当前行。
              clock: const _FixedClock(5200),
              playing: false,
              appearance: KaraokeLyricsAppearance(inactiveLines: mode),
            ),
          ),
        ),
      );
    }

    double opacityOf(WidgetTester tester, int row) => tester
        .widget<AnimatedOpacity>(
          find.descendant(
            of: find.byKey(ValueKey<int>(row)),
            matching: find.byType(AnimatedOpacity),
          ),
        )
        .opacity;

    bool blurredRow(WidgetTester tester, int row) => tester
        .widget<ImageFiltered>(
          find.descendant(
            of: find.byKey(ValueKey<int>(row)),
            matching: find.byType(ImageFiltered),
          ),
        )
        .enabled;

    testWidgets('隐藏：只剩当前行，看不见的行不接点按', (WidgetTester tester) async {
      await pumpView(tester, KaraokeInactiveLines.hidden);
      await tester.pump(const Duration(seconds: 1));
      expect(opacityOf(tester, 1), 1);
      expect(opacityOf(tester, 0), 0);
      expect(opacityOf(tester, 2), 0);
      expect(
        tester
            .widget<IgnorePointer>(
              find
                  .descendant(
                    of: find.byKey(const ValueKey<int>(2)),
                    matching: find.byType(IgnorePointer),
                  )
                  .first,
            )
            .ignoring,
        isTrue,
      );
    });

    testWidgets('清晰：前后句可见且不模糊；模糊：前后句有模糊层', (WidgetTester tester) async {
      await pumpView(tester, KaraokeInactiveLines.clear);
      await tester.pump(const Duration(seconds: 1));
      expect(opacityOf(tester, 0), greaterThan(0));
      expect(blurredRow(tester, 0), isFalse);
      await pumpView(tester, KaraokeInactiveLines.blur);
      await tester.pump(const Duration(seconds: 1));
      expect(opacityOf(tester, 0), greaterThan(0));
      expect(blurredRow(tester, 0), isTrue);
      expect(blurredRow(tester, 1), isFalse, reason: '当前行不模糊');
    });
  });

  group('schema 声明', () {
    test('新增四项的默认值与读写', () {
      expect(
        (_item('music.lyrics_font_scale') as SettingsSliderItem).defaultValue,
        100,
      );
      expect(
        (_item('music.lyrics_align')
                as SettingsSegmentedItem<KaraokeLyricsAlign>)
            .defaultValue,
        KaraokeLyricsAlign.start,
      );
      expect(
        (_item('music.lyrics_inactive_lines')
                as SettingsSegmentedItem<KaraokeInactiveLines>)
            .options
            .map((SettingsSegmentOption<KaraokeInactiveLines> o) => o.value),
        KaraokeInactiveLines.values,
      );
      expect(
        (_item('music.lyrics_syllable_highlight') as SettingsSwitchItem)
            .defaultValue,
        isTrue,
      );
    });

    test('四个页签各有分组，每个分组都属于某个页签', () {
      final SettingsDestination d = buildMusicLyricsDestination();
      expect(d.tabs.map((SettingsDestinationTab t) => t.id), <String>[
        'display',
        'backdrop',
        'visualizer',
        'behavior',
      ]);
      for (final SettingsDestinationTab tab in d.tabs) {
        expect(d.tabPage(tab.id).sections, isNotEmpty, reason: tab.id);
      }
      expect(d.sections.where((SettingsSection s) => s.tab == null), isEmpty);
      expect(d.tabOfItem('music.visualizer_mode'), kMusicLyricsVisualizerTab);
      // 旧的两项被三态 / 三选一取代，不再声明。
      final List<String> ids = <String>[
        for (final SettingsSection s in d.sections)
          for (final SettingsItem i in s.items) i.id,
      ];
      expect(ids, isNot(contains('music.lyrics_blur_inactive')));
      expect(ids, isNot(contains('music.lyrics_mv_backdrop')));
    });

    test('快捷面板投影的就是设置页声明的那几行（同一份定义）', () {
      final List<SettingsItem> quick = musicLyricsQuickItems(
        kMusicLyricsQuickItemIds,
      );
      expect(
        quick.map((SettingsItem i) => i.id).toList(),
        kMusicLyricsQuickItemIds,
      );
    });
  });

  group('背景三选一落到存量两键', () {
    testWidgets('MV / 流体 / 封面', (WidgetTester tester) async {
      final VideoSheetHarness harness =
          await tester.runAsync(VideoSheetHarness.create) as VideoSheetHarness;
      addTearDown(() => tester.runAsync(harness.dispose));
      final SettingsSegmentedItem<MusicLyricsBackdropKind> kind =
          _item('music.lyrics_backdrop_kind')
              as SettingsSegmentedItem<MusicLyricsBackdropKind>;
      late SettingsContext c;
      await tester.pumpWidget(
        harness.scope(
          child: MaterialApp(
            home: Consumer(
              builder: (BuildContext ctx, WidgetRef ref, Widget? _) {
                c = SettingsContext(
                  context: ctx,
                  ref: ref,
                  readerSource: ReaderFushiSource.instance,
                  refresh: () {},
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      final MusicPreferences musicPrefs = MusicPreferences(
        c.appModel.prefsRepo,
      );
      expect(kind.selected(c), MusicLyricsBackdropKind.mv);

      await tester.runAsync(
        () async => kind.onChanged(c, MusicLyricsBackdropKind.cover),
      );
      expect(musicPrefs.musicLyricsMvBackdrop, isFalse);
      expect(musicPrefs.musicLyricsBackdropStyle, 'classic');
      expect(kind.selected(c), MusicLyricsBackdropKind.cover);

      await tester.runAsync(
        () async => kind.onChanged(c, MusicLyricsBackdropKind.fluid),
      );
      expect(musicPrefs.musicLyricsMvBackdrop, isFalse);
      expect(
        musicPrefs.hasStoredMusicLyricsBackdropStyle,
        isFalse,
        reason: '从封面回到流体 = 回到出厂默认样式（删行，不钉成手选）',
      );
      expect(kind.selected(c), MusicLyricsBackdropKind.fluid);

      await tester.runAsync(
        () async => kind.onChanged(c, MusicLyricsBackdropKind.mv),
      );
      expect(musicPrefs.musicLyricsMvBackdrop, isTrue);
      expect(kind.selected(c), MusicLyricsBackdropKind.mv);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    // 反馈 z4z3oO-4Il：自选背景图。图片本身在自选背景图库里（不是偏好），背景选「图片」=
    // 关 MV + 图片样式；控制通道用 path 参数代替文件选择器。
    testWidgets('图片：已有自选图时直接切过去；移除图片回到出厂默认样式', (WidgetTester tester) async {
      final VideoSheetHarness harness =
          await tester.runAsync(VideoSheetHarness.create) as VideoSheetHarness;
      addTearDown(() => tester.runAsync(harness.dispose));
      final Directory temp = Directory.systemTemp.createTempSync(
        'fushi_lyrics_backdrop_settings_',
      );
      addTearDown(() => temp.deleteSync(recursive: true));
      final MusicLyricsBackdropImageStore store = MusicLyricsBackdropImageStore(
        Directory('${temp.path}/store'),
      );
      MusicLyricsBackdropImageStore.debugSetShared(store);
      addTearDown(() => MusicLyricsBackdropImageStore.debugSetShared(null));
      final File picture = File('${temp.path}/wall.png')
        ..writeAsBytesSync(<int>[1, 2, 3]);

      final SettingsSegmentedItem<MusicLyricsBackdropKind> kind =
          _item('music.lyrics_backdrop_kind')
              as SettingsSegmentedItem<MusicLyricsBackdropKind>;
      final SettingsActionItem image =
          _item('music.lyrics_backdrop_image') as SettingsActionItem;
      final SettingsSliderItem blur =
          _item('music.lyrics_backdrop_blur') as SettingsSliderItem;
      late SettingsContext c;
      await tester.pumpWidget(
        harness.scope(
          child: MaterialApp(
            home: Consumer(
              builder: (BuildContext ctx, WidgetRef ref, Widget? _) {
                c = SettingsContext(
                  context: ctx,
                  ref: ref,
                  readerSource: ReaderFushiSource.instance,
                  refresh: () {},
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      final PreferencesRepository prefs = c.appModel.prefsRepo;
      expect(blur.isVisible(c), isFalse, reason: '流体样式不读模糊强度');

      // 控制通道给图片文件：存进库并切到图片背景。
      final Object? added = await tester.runAsync<Object?>(
        () => image.cli!.run!(c, <String, String>{'path': picture.path}),
      );
      final String? stored = store.image.value;
      expect(stored, isNotNull);
      expect(added, <String, Object?>{'image': stored});
      expect(File(stored!).readAsBytesSync(), <int>[1, 2, 3]);
      final MusicPreferences musicPrefs = MusicPreferences(prefs);
      expect(musicPrefs.musicLyricsMvBackdrop, isFalse);
      expect(musicPrefs.musicLyricsBackdropStyle, 'image');
      expect(kind.selected(c), MusicLyricsBackdropKind.image);
      expect(blur.isVisible(c), isTrue);

      // 模糊强度：滑条按 % 读写。
      await tester.runAsync(() async => blur.onChanged(c, 40));
      expect(musicPrefs.musicLyricsBackdropBlur, 0.4);
      expect(blur.value(c), 40);

      // 切走再切回「图片」：库里有图，不用再选。
      await tester.runAsync(
        () async => kind.onChanged(c, MusicLyricsBackdropKind.fluid),
      );
      expect(musicPrefs.hasStoredMusicLyricsBackdropStyle, isFalse);
      expect(kind.selected(c), MusicLyricsBackdropKind.fluid);
      expect(blur.isVisible(c), isFalse);
      await tester.runAsync(
        () async => kind.onChanged(c, MusicLyricsBackdropKind.image),
      );
      expect(kind.selected(c), MusicLyricsBackdropKind.image);
      expect(store.image.value, stored);

      // 封面也是静态铺图：模糊强度同样可调。
      await tester.runAsync(
        () async => kind.onChanged(c, MusicLyricsBackdropKind.cover),
      );
      expect(blur.isVisible(c), isTrue);
      await tester.runAsync(
        () async => kind.onChanged(c, MusicLyricsBackdropKind.image),
      );

      // 控制通道不给 path = 移除：图删掉，正选着「图片」的样式回到出厂默认（删行）。
      final Object? removed = await tester.runAsync<Object?>(
        () => image.cli!.run!(c, <String, String>{}),
      );
      expect(removed, <String, Object?>{'image': null});
      expect(store.image.value, isNull);
      expect(File(stored).existsSync(), isFalse);
      expect(musicPrefs.hasStoredMusicLyricsBackdropStyle, isFalse);
      expect(kind.selected(c), MusicLyricsBackdropKind.fluid);

      // 不存在的文件：拒绝，不改设置。
      await tester.runAsync(() async {
        await expectLater(
          image.cli!.run!(c, <String, String>{
            'path': '${temp.path}/missing.png',
          }),
          throwsArgumentError,
        );
      });
      expect(kind.selected(c), MusicLyricsBackdropKind.fluid);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('设置页：页签 + 实时预览', () {
    testWidgets('宽屏：左设置右预览，页签切换只换分组', (WidgetTester tester) async {
      await _pumpSettingsPage(tester, size: const Size(1280, 800));
      final Finder preview = find.byKey(
        const ValueKey<String>('music_lyrics_settings_preview'),
      );
      expect(preview, findsOneWidget);
      expect(find.byKey(const ValueKey<String>('settings-tabs')), findsOne);
      expect(
        find.byKey(const ValueKey<String>('music.lyrics_font_scale')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('music.visualizer_mode')),
        findsNothing,
      );
      // 并排：预览在设置列右边。
      expect(
        tester.getTopLeft(preview).dx,
        greaterThan(
          tester
              .getTopRight(
                find.byKey(const ValueKey<String>('music.lyrics_font_scale')),
              )
              .dx,
        ),
      );
      // 页签就是分页导航：分组不再进页壳的跳转条（否则叠在页签条 / 预览上）。
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(SettingsSectionJumpBar), findsNothing);
      // 没在放歌：预览用示例歌词。
      expect(
        find.byKey(const ValueKey<String>('music_lyrics_preview_tag')),
        findsOneWidget,
      );
      expect(find.byType(KaraokeLyricsView), findsOneWidget);

      // 换页签走页签条自己的回调（测试字体下英文页签宽，部分页签收进溢出菜单）。
      tester
          .widget<LibrarySectionTabs<String>>(
            find.byKey(const ValueKey<String>('settings-tabs')),
          )
          .onChanged!('behavior');
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        find.byKey(const ValueKey<String>('music.lyrics_lookup_pause')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('music.lyrics_font_scale')),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('改设置预览即时跟上（字号 / 非当前行）', (WidgetTester tester) async {
      final VideoSheetHarness harness = await _pumpSettingsPage(
        tester,
        size: const Size(1280, 800),
      );
      KaraokeLyricsAppearance appearance() => tester
          .widget<KaraokeLyricsView>(find.byType(KaraokeLyricsView))
          .appearance;
      final double base = appearance().fontSize;
      final MusicPreferences musicPrefs = MusicPreferences(
        harness.appModel.prefsRepo,
      );
      await tester.runAsync(() => musicPrefs.setMusicLyricsFontScale(1.5));
      await tester.runAsync(
        () =>
            musicPrefs.setMusicLyricsInactiveLines(KaraokeInactiveLines.hidden),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(appearance().fontSize, closeTo(base * 1.5, 0.001));
      expect(appearance().inactiveLines, KaraokeInactiveLines.hidden);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('窄屏：预览在顶部', (WidgetTester tester) async {
      await _pumpSettingsPage(tester, size: const Size(400, 860));
      final Finder preview = find.byKey(
        const ValueKey<String>('music_lyrics_settings_preview'),
      );
      expect(preview, findsOneWidget);
      expect(
        tester.getBottomLeft(preview).dy,
        lessThanOrEqualTo(
          tester
              .getTopLeft(find.byKey(const ValueKey<String>('settings-tabs')))
              .dy,
        ),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('搜索跳到别的页签里的项：直接开在那一页', (WidgetTester tester) async {
      SettingsSearchReveal.pendingItemId = 'music.lyrics_lookup_pause';
      addTearDown(() => SettingsSearchReveal.pendingItemId = null);
      await _pumpSettingsPage(tester, size: const Size(1280, 800));
      expect(
        find.byKey(const ValueKey<String>('music.lyrics_lookup_pause')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('music.lyrics_font_scale')),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('歌词页快捷面板', () {
    testWidgets('投影行 + 偏移 +「全部歌词设置…」；副行说明跟当前这首', (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);
      final VideoSheetHarness harness =
          await tester.runAsync(VideoSheetHarness.create) as VideoSheetHarness;
      addTearDown(() => tester.runAsync(harness.dispose));
      final ValueNotifier<MusicLyricsExtras> extras =
          ValueNotifier<MusicLyricsExtras>(
            const MusicLyricsExtras(
              translation: true,
              romanization: false,
              ruby: true,
            ),
          );
      addTearDown(extras.dispose);
      int autoSyncs = 0;
      final ValueNotifier<int> offset = ValueNotifier<int>(0);
      addTearDown(offset.dispose);
      await tester.pumpWidget(
        harness.scope(
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (BuildContext context, WidgetRef ref, _) => TextButton(
                  key: const ValueKey<String>('open'),
                  onPressed: () => showMusicSidePanel(
                    context: context,
                    initial: 'settings',
                    panels: <MusicSidePanel>[
                      MusicSidePanel(
                        id: 'settings',
                        icon: FushiIcons.settings,
                        label: t.settings,
                        builder: (BuildContext _) => MusicPlayerSettingsPanel(
                          settingsRef: ref,
                          hasLyrics: true,
                          extras: extras,
                          offset: MusicLyricsOffsetControl(
                            offsetMs: offset,
                            nudge: (int d) => offset.value += d,
                            autoSync: () => autoSyncs++,
                          ),
                        ),
                      ),
                    ],
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey<String>('open')));
      await tester.pump(const Duration(milliseconds: 600));
      for (final String id in <String>[
        ...kMusicLyricsQuickItemIds,
        'music.lyrics_offset',
        'music.lyrics_all_settings',
      ]) {
        expect(find.byKey(ValueKey<String>(id)), findsOneWidget, reason: id);
      }
      // 说明按当前这首：罗马音缺失，翻译 / 注音有。
      expect(
        find.text(t.music_lyrics_show_romanization_missing),
        findsOneWidget,
      );
      expect(find.text(t.music_lyrics_show_translation_missing), findsNothing);
      // 切歌：翻译也没了，说明跟着变（面板没关）。
      extras.value = MusicLyricsExtras.none;
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.byKey(const ValueKey<String>('music_player_settings_panel')),
        findsOneWidget,
      );
      expect(
        find.text(t.music_lyrics_show_translation_missing),
        findsOneWidget,
      );

      // 偏移：面板里的 + 一档 = +100 ms，经歌词页的 nudge 落库。
      final Finder later = find.descendant(
        of: find.byKey(const ValueKey<String>('music.lyrics_offset')),
        matching: find.byTooltip(t.increase),
      );
      await tester.ensureVisible(later);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(later);
      await tester.pump(const Duration(milliseconds: 100));
      expect(offset.value, 100);
      expect(find.text('100 ms'), findsOneWidget);

      // 偏移旁边就是「按音频自动对时」：收起面板再跑。
      final Finder sync = find.byKey(
        const ValueKey<String>('music.lyrics_auto_sync'),
      );
      await tester.ensureVisible(sync);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text(t.music_lyrics_auto_sync_action));
      // 第一帧只是让收起动画起步，下一帧才走完。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(autoSyncs, 1);
      expect(
        find.byKey(const ValueKey<String>('music_player_settings_panel')),
        findsNothing,
      );
    });
  });

  test('示例歌词：逐字时间轴，带注音 / 罗马音 / 译文', () {
    final LyricTimeline t = musicLyricsSampleTimeline();
    expect(t.isSynced, isTrue);
    expect(t.timingQuality.isPerSyllable, isTrue);
    expect(t.lines, hasLength(4));
    for (final LyricLine l in t.lines) {
      expect(l.romanization, isNotEmpty);
      expect(l.primaryTranslation, isNotEmpty);
      expect(l.syllables.any((LyricSyllable s) => s.ruby != null), isTrue);
    }
  });
}
