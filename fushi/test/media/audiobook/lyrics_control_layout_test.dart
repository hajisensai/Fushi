import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_control_layout.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_player_apple.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_player_contract.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_player_md3.dart';

/// 歌词模式次要按钮布局（2026-10-25 用户：「睡眠定时砍掉，换为启动统计或者关闭
/// 统计」「可以自定义布局可以自定义快捷键」）。
class _FakeClock implements LyricsPlayerClock {
  @override
  Duration get position => const Duration(seconds: 42);

  @override
  Duration get duration => const Duration(minutes: 10);

  @override
  LyricsPlayerStats get stats => LyricsPlayerStats.empty;
}

LyricsControlLayout _moved(
  LyricsControlLayout base,
  LyricsControlItem item,
  LyricsControlSlot slot,
) => LyricsControlLayout.fromCore(base.core.moveItem(item, slot));

void main() {
  group('LyricsControlLayout 模型', () {
    test('出厂布局：睡眠定时换成计时键，宽 / 窄各一份', () {
      expect(
        LyricsControlLayout.defaults.itemsIn(LyricsControlSlot.toolbar),
        <LyricsControlItem>[
          LyricsControlItem.speed,
          LyricsControlItem.volume,
          LyricsControlItem.avSync,
          LyricsControlItem.studyTimer,
          LyricsControlItem.replayCue,
          LyricsControlItem.mask,
          LyricsControlItem.typography,
          LyricsControlItem.visualizer,
          LyricsControlItem.statistics,
        ],
      );
      expect(
        LyricsControlLayout.defaults.itemsIn(LyricsControlSlot.top),
        <LyricsControlItem>[
          LyricsControlItem.bookMode,
          LyricsControlItem.swapSides,
        ],
      );
      expect(
        LyricsControlLayout.compactDefaults.itemsIn(LyricsControlSlot.top),
        <LyricsControlItem>[
          LyricsControlItem.mask,
          LyricsControlItem.typography,
          LyricsControlItem.statistics,
        ],
      );
      // 导出当前字幕（反馈 iUtGmIlZiD）：窄屏补在播放卡工具条末尾。
      expect(
        LyricsControlLayout.compactDefaults.itemsIn(LyricsControlSlot.toolbar),
        <LyricsControlItem>[
          LyricsControlItem.speed,
          LyricsControlItem.studyTimer,
          LyricsControlItem.replayCue,
          LyricsControlItem.exportSubtitle,
        ],
      );
      expect(
        LyricsControlLayout.compactDefaults.core.removedItems,
        <LyricsControlItem>[
          LyricsControlItem.bookMode,
          LyricsControlItem.swapSides,
        ],
      );
    });

    test('编码往返保持顺序与移除集', () {
      final LyricsControlLayout custom = _moved(
        _moved(
          LyricsControlLayout.compactDefaults,
          LyricsControlItem.statistics,
          LyricsControlSlot.hidden,
        ),
        LyricsControlItem.replayCue,
        LyricsControlSlot.overflow,
      );
      final LyricsControlLayout decoded = LyricsControlLayout.decode(
        custom.encode(),
        fallback: LyricsControlLayout.compactDefaults,
      );
      expect(decoded, custom);
      // 出厂「更多」里已有歌词动画 / 进度跳转 / 跳转记录 / 音量 / 同步，挪进来的重播排在其后。
      expect(decoded.itemsIn(LyricsControlSlot.overflow), <LyricsControlItem>[
        LyricsControlItem.visualizer,
        LyricsControlItem.positionJump,
        LyricsControlItem.jumpHistory,
        LyricsControlItem.volume,
        LyricsControlItem.avSync,
        LyricsControlItem.replayCue,
      ]);
      expect(decoded.core.removedItems, contains(LyricsControlItem.statistics));
    });

    test('空 / 坏 JSON 回落出厂；缺席的按钮按出厂位置回填', () {
      expect(LyricsControlLayout.decode(''), LyricsControlLayout.defaults);
      expect(
        LyricsControlLayout.decode('{not json'),
        LyricsControlLayout.defaults,
      );
      // 旧版本存下的布局里没有 swapSides：回填到出厂的顶部区。
      final LyricsControlLayout partial = LyricsControlLayout.decode(
        jsonEncode(<String, Object>{
          'version': 1,
          'slots': <String, List<String>>{
            'toolbar': <String>['speed', 'mask'],
            'top': <String>['bookMode'],
          },
          'removed': <String>[
            'studyTimer',
            'replayCue',
            'typography',
            'statistics',
          ],
        }),
      );
      expect(partial.itemsIn(LyricsControlSlot.top), <LyricsControlItem>[
        LyricsControlItem.bookMode,
        LyricsControlItem.swapSides,
      ]);
      // 同步键（反馈 G5xYgLcp4p）也是后加的：按宽屏出厂位置回填进工具条。
      expect(partial.itemsIn(LyricsControlSlot.toolbar), <LyricsControlItem>[
        LyricsControlItem.speed,
        LyricsControlItem.mask,
        LyricsControlItem.volume,
        LyricsControlItem.avSync,
        LyricsControlItem.visualizer,
      ]);
      // 窄屏存量布局：同步键回填进「更多」。
      final LyricsControlLayout compactPartial = LyricsControlLayout.decode(
        jsonEncode(<String, Object>{
          'version': 1,
          'slots': <String, List<String>>{
            'toolbar': <String>['speed'],
            'overflow': <String>['positionJump', 'jumpHistory'],
          },
        }),
        fallback: LyricsControlLayout.compactDefaults,
      );
      expect(
        compactPartial.itemsIn(LyricsControlSlot.overflow),
        contains(LyricsControlItem.avSync),
      );
      // 进度跳转 / 跳转记录 / 导出当前字幕是后加的：存量布局按出厂位置回填进「更多」。
      expect(partial.itemsIn(LyricsControlSlot.overflow), <LyricsControlItem>[
        LyricsControlItem.positionJump,
        LyricsControlItem.jumpHistory,
        LyricsControlItem.exportSubtitle,
      ]);
      // 窄屏存量布局：导出当前字幕回填进播放卡工具条。
      expect(
        compactPartial.itemsIn(LyricsControlSlot.toolbar),
        contains(LyricsControlItem.exportSubtitle),
      );
    });

    test('进度跳转 / 跳转记录出厂在「更多」（宽 / 窄都是）', () {
      expect(
        LyricsControlLayout.defaults.itemsIn(LyricsControlSlot.overflow),
        <LyricsControlItem>[
          LyricsControlItem.positionJump,
          LyricsControlItem.jumpHistory,
          LyricsControlItem.exportSubtitle,
        ],
      );
      // 窄屏两处都没有空位：同步键出厂排在「更多」末尾。
      expect(
        LyricsControlLayout.compactDefaults.itemsIn(LyricsControlSlot.overflow),
        <LyricsControlItem>[
          LyricsControlItem.visualizer,
          LyricsControlItem.positionJump,
          LyricsControlItem.jumpHistory,
          LyricsControlItem.volume,
          LyricsControlItem.avSync,
        ],
      );
    });
  });

  final Map<String, LyricsPlayerDesign> designs = <String, LyricsPlayerDesign>{
    'md3': const Md3LyricsPlayerDesign(),
    'apple': const AppleLyricsPlayerDesign(),
  };
  final Map<String, Size> sizes = <String, Size>{
    'wide': const Size(1280, 760),
    'narrow': const Size(390, 844),
  };

  const ValueKey<String> timerKey = ValueKey<String>(
    'lyrics_study_timer_button',
  );
  const ValueKey<String> statsKey = ValueKey<String>(
    'lyrics_statistics_button',
  );

  for (final MapEntry<String, LyricsPlayerDesign> d in designs.entries) {
    for (final MapEntry<String, Size> s in sizes.entries) {
      Future<void> pump(
        WidgetTester tester, {
        required LyricsControlLayout wide,
        required LyricsControlLayout compact,
        required bool paused,
        VoidCallback? onToggleStatsTimer,
        VoidCallback? onOpenStatistics,
      }) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = s.value;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (BuildContext context) => d.value.buildChrome(
                  context,
                  LyricsPlayerData(
                    title: '四つ子ぐらし',
                    cover: null,
                    isPlaying: true,
                    speed: 1,
                    lyricsMasked: false,
                    clock: _FakeClock(),
                    statsTimerPaused: paused,
                    wideControls: wide,
                    compactControls: compact,
                  ),
                  LyricsPlayerCallbacks(
                    onClose: () {},
                    onPlayPause: () {},
                    onPreviousCue: () {},
                    onNextCue: () {},
                    onSeek: (_) {},
                    onToggleMask: () {},
                    onOpenStatistics: onOpenStatistics ?? () {},
                    onSpeedChanged: (_) {},
                    onMore: (_) {},
                    onTapBackground: () {},
                    onReplayCue: () {},
                    onToggleStatsTimer: onToggleStatsTimer,
                  ),
                  size: s.value,
                  padding: EdgeInsets.zero,
                  lyricsRect: d.value.lyricsRect(
                    context,
                    s.value,
                    EdgeInsets.zero,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }

      testWidgets('${d.key} ${s.key}：计时键接到回调，睡眠定时已移除', (
        WidgetTester tester,
      ) async {
        int toggles = 0;
        await pump(
          tester,
          wide: LyricsControlLayout.defaults,
          compact: LyricsControlLayout.compactDefaults,
          paused: false,
          onToggleStatsTimer: () => toggles++,
        );
        expect(find.byKey(timerKey), findsOneWidget);
        await tester.tap(find.byKey(timerKey));
        await tester.pump();
        expect(toggles, 1);
        expect(
          find.byKey(const ValueKey<String>('lyrics_sleep_timer_button')),
          findsNothing,
          reason: '睡眠定时已从歌词页移除',
        );

        // 没接回调的宿主不画计时键。
        await pump(
          tester,
          wide: LyricsControlLayout.defaults,
          compact: LyricsControlLayout.compactDefaults,
          paused: true,
        );
        expect(find.byKey(timerKey), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('${d.key} ${s.key}：按布局移出 / 收进 ⋯ 的按钮不画在页上', (
        WidgetTester tester,
      ) async {
        int stats = 0;
        await pump(
          tester,
          wide: LyricsControlLayout.defaults,
          compact: LyricsControlLayout.compactDefaults,
          paused: false,
          onToggleStatsTimer: () {},
          onOpenStatistics: () => stats++,
        );
        expect(find.byKey(statsKey), findsOneWidget);
        await tester.tap(find.byKey(statsKey));
        expect(stats, 1);

        await pump(
          tester,
          wide: _moved(
            _moved(
              LyricsControlLayout.defaults,
              LyricsControlItem.statistics,
              LyricsControlSlot.overflow,
            ),
            LyricsControlItem.studyTimer,
            LyricsControlSlot.hidden,
          ),
          compact: _moved(
            _moved(
              LyricsControlLayout.compactDefaults,
              LyricsControlItem.statistics,
              LyricsControlSlot.overflow,
            ),
            LyricsControlItem.studyTimer,
            LyricsControlSlot.hidden,
          ),
          paused: false,
          onToggleStatsTimer: () {},
        );
        expect(find.byKey(statsKey), findsNothing);
        expect(find.byKey(timerKey), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('${d.key} ${s.key}：按钮可在顶部与工具条之间搬动', (
        WidgetTester tester,
      ) async {
        // 把计时键搬到顶部：仍然只画一份、照常可点。
        int toggles = 0;
        await pump(
          tester,
          wide: _moved(
            LyricsControlLayout.defaults,
            LyricsControlItem.studyTimer,
            LyricsControlSlot.top,
          ),
          compact: _moved(
            LyricsControlLayout.compactDefaults,
            LyricsControlItem.studyTimer,
            LyricsControlSlot.top,
          ),
          paused: true,
          onToggleStatsTimer: () => toggles++,
        );
        expect(find.byKey(timerKey), findsOneWidget);
        await tester.tap(find.byKey(timerKey));
        expect(toggles, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
  // 「进度跳转」「跳转记录」两颗新按钮：六种外观（MD3 / Apple × 经典 / 新版）在宽 /
  // 窄屏都能摆出、点得动；还没有跳转记录时「跳转记录」置灰而不是消失。
  final Map<String, LyricsPlayerDesign> allDesigns =
      <String, LyricsPlayerDesign>{
        'md3 classic': const Md3LyricsPlayerDesign(),
        'apple classic': const AppleLyricsPlayerDesign(),
        'md3 modern': const Md3ModernLyricsPlayerDesign(compactExpanded: false),
        'apple modern': const AppleModernLyricsPlayerDesign(
          compactExpanded: false,
        ),
      };
  LyricsControlLayout jumpOnTop(LyricsControlLayout base) {
    LyricsControlLayout out = base;
    for (final LyricsControlItem item in <LyricsControlItem>[
      LyricsControlItem.mask,
      LyricsControlItem.typography,
      LyricsControlItem.statistics,
      LyricsControlItem.replayCue,
      LyricsControlItem.studyTimer,
    ]) {
      out = _moved(out, item, LyricsControlSlot.hidden);
    }
    out = _moved(out, LyricsControlItem.positionJump, LyricsControlSlot.top);
    return _moved(out, LyricsControlItem.jumpHistory, LyricsControlSlot.top);
  }

  for (final MapEntry<String, LyricsPlayerDesign> d in allDesigns.entries) {
    for (final MapEntry<String, Size> s in sizes.entries) {
      testWidgets('${d.key} ${s.key}：进度跳转 / 跳转记录键可摆出、可点，'
          '无记录时置灰', (WidgetTester tester) async {
        int jumps = 0;
        int panels = 0;
        Future<void> pump({required bool hasHistory}) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = s.value;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (BuildContext context) => d.value.buildChrome(
                    context,
                    LyricsPlayerData(
                      title: '四つ子ぐらし',
                      cover: null,
                      isPlaying: false,
                      speed: 1,
                      lyricsMasked: false,
                      clock: _FakeClock(),
                      wideControls: jumpOnTop(LyricsControlLayout.defaults),
                      compactControls: jumpOnTop(
                        LyricsControlLayout.compactDefaults,
                      ),
                    ),
                    LyricsPlayerCallbacks(
                      onClose: () {},
                      onPlayPause: () {},
                      onPreviousCue: () {},
                      onNextCue: () {},
                      onSeek: (_) {},
                      onToggleMask: () {},
                      onOpenStatistics: () {},
                      onSpeedChanged: (_) {},
                      onMore: (_) {},
                      onTapBackground: () {},
                      onPositionJump: () => jumps++,
                      onOpenJumpHistory: hasHistory ? () => panels++ : null,
                    ),
                    size: s.value,
                    padding: EdgeInsets.zero,
                    lyricsRect: d.value.lyricsRect(
                      context,
                      s.value,
                      EdgeInsets.zero,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump(const Duration(seconds: 1));
        }

        const ValueKey<String> jumpKey = ValueKey<String>(
          'lyrics_position_jump_button',
        );
        const ValueKey<String> historyKey = ValueKey<String>(
          'lyrics_jump_history_button',
        );
        await pump(hasHistory: false);
        expect(find.byKey(jumpKey), findsOneWidget);
        expect(find.byKey(historyKey), findsOneWidget, reason: '无记录也摆出');
        await tester.tap(find.byKey(jumpKey));
        await tester.pump();
        expect(jumps, 1);
        await tester.tap(find.byKey(historyKey));
        await tester.pump();
        expect(panels, 0, reason: '无记录时置灰、点了不动');

        await pump(hasHistory: true);
        await tester.tap(find.byKey(historyKey));
        await tester.pump();
        expect(panels, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  // 音量键与音画同步键（反馈 G5xYgLcp4p）：四种外观在宽 / 窄屏都能摆出，点下去把按钮锚点
  // 交给页面弹出对应面板；宿主没接回调时不画。
  for (final LyricsControlItem panelItem in <LyricsControlItem>[
    LyricsControlItem.avSync,
    LyricsControlItem.volume,
  ]) {
    final bool volume = panelItem == LyricsControlItem.volume;
    LyricsControlLayout panelOnTop(LyricsControlLayout base) {
      LyricsControlLayout out = base;
      for (final LyricsControlItem item in <LyricsControlItem>[
        LyricsControlItem.mask,
        LyricsControlItem.typography,
        LyricsControlItem.statistics,
        LyricsControlItem.replayCue,
        LyricsControlItem.studyTimer,
      ]) {
        out = _moved(out, item, LyricsControlSlot.hidden);
      }
      return _moved(out, panelItem, LyricsControlSlot.top);
    }

    for (final MapEntry<String, LyricsPlayerDesign> d in allDesigns.entries) {
      for (final MapEntry<String, Size> s in sizes.entries) {
        testWidgets('${d.key} ${s.key}：$panelItem 可摆出，点下去交出锚点；无回调不画', (
          WidgetTester tester,
        ) async {
          final List<LyricsMenuAnchor> anchors = <LyricsMenuAnchor>[];
          Future<void> pump({required bool wired}) async {
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = s.value;
            addTearDown(tester.view.reset);
            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: Builder(
                    builder: (BuildContext context) => d.value.buildChrome(
                      context,
                      LyricsPlayerData(
                        title: '四つ子ぐらし',
                        cover: null,
                        isPlaying: false,
                        speed: 1,
                        lyricsMasked: false,
                        clock: _FakeClock(),
                        wideControls: panelOnTop(LyricsControlLayout.defaults),
                        compactControls: panelOnTop(
                          LyricsControlLayout.compactDefaults,
                        ),
                      ),
                      LyricsPlayerCallbacks(
                        onClose: () {},
                        onPlayPause: () {},
                        onPreviousCue: () {},
                        onNextCue: () {},
                        onSeek: (_) {},
                        onToggleMask: () {},
                        onOpenStatistics: () {},
                        onSpeedChanged: (_) {},
                        onMore: (_) {},
                        onTapBackground: () {},
                        onAvSyncPanel: wired && !volume ? anchors.add : null,
                        onVolumePanel: wired && volume ? anchors.add : null,
                      ),
                      size: s.value,
                      padding: EdgeInsets.zero,
                      lyricsRect: d.value.lyricsRect(
                        context,
                        s.value,
                        EdgeInsets.zero,
                      ),
                    ),
                  ),
                ),
              ),
            );
            await tester.pump(const Duration(seconds: 1));
          }

          final ValueKey<String> panelKey = ValueKey<String>(
            volume ? 'lyrics_volume_button' : 'lyrics_av_sync_button',
          );
          await pump(wired: true);
          expect(find.byKey(panelKey), findsOneWidget);
          await tester.tap(find.byKey(panelKey));
          await tester.pump();
          expect(anchors, hasLength(1));
          expect(anchors.single.rect.isEmpty, isFalse, reason: '面板要锚在按钮上');

          await pump(wired: false);
          expect(find.byKey(panelKey), findsNothing);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        });
      }
    }
  }
  // 导出当前字幕（反馈 iUtGmIlZiD）：四种外观在宽 / 窄屏都能摆出、点得动；宿主没接
  // 回调时不画。经典两套的窄屏出厂就摆在播放卡工具条（手机右下角那一格）。
  LyricsControlLayout exportOnTop(LyricsControlLayout base) {
    LyricsControlLayout out = base;
    for (final LyricsControlItem item in <LyricsControlItem>[
      LyricsControlItem.mask,
      LyricsControlItem.typography,
      LyricsControlItem.statistics,
      LyricsControlItem.replayCue,
      LyricsControlItem.studyTimer,
    ]) {
      out = _moved(out, item, LyricsControlSlot.hidden);
    }
    return _moved(out, LyricsControlItem.exportSubtitle, LyricsControlSlot.top);
  }

  const ValueKey<String> exportKey = ValueKey<String>(
    'lyrics_export_subtitle_button',
  );

  Future<void> pumpExport(
    WidgetTester tester, {
    required LyricsPlayerDesign design,
    required Size size,
    required LyricsControlLayout wide,
    required LyricsControlLayout compact,
    required VoidCallback? onExportSubtitle,
    VoidCallback? onOpenVisualizer,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => design.buildChrome(
              context,
              LyricsPlayerData(
                title: '四つ子ぐらし',
                cover: null,
                isPlaying: false,
                speed: 1,
                lyricsMasked: false,
                clock: _FakeClock(),
                wideControls: wide,
                compactControls: compact,
              ),
              LyricsPlayerCallbacks(
                onClose: () {},
                onPlayPause: () {},
                onPreviousCue: () {},
                onNextCue: () {},
                onSeek: (_) {},
                onToggleMask: () {},
                onOpenStatistics: () {},
                onSpeedChanged: (_) {},
                onMore: (_) {},
                onTapBackground: () {},
                onExportSubtitle: onExportSubtitle,
                onOpenVisualizer: onOpenVisualizer,
              ),
              size: size,
              padding: EdgeInsets.zero,
              lyricsRect: design.lyricsRect(context, size, EdgeInsets.zero),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
  }

  for (final MapEntry<String, LyricsPlayerDesign> d in allDesigns.entries) {
    for (final MapEntry<String, Size> s in sizes.entries) {
      testWidgets('${d.key} ${s.key}：导出当前字幕键可摆出、可点；无回调不画', (
        WidgetTester tester,
      ) async {
        int exports = 0;
        await pumpExport(
          tester,
          design: d.value,
          size: s.value,
          wide: exportOnTop(LyricsControlLayout.defaults),
          compact: exportOnTop(LyricsControlLayout.compactDefaults),
          onExportSubtitle: () => exports++,
        );
        expect(find.byKey(exportKey), findsOneWidget);
        await tester.tap(find.byKey(exportKey));
        await tester.pump();
        expect(exports, 1);

        await pumpExport(
          tester,
          design: d.value,
          size: s.value,
          wide: exportOnTop(LyricsControlLayout.defaults),
          compact: exportOnTop(LyricsControlLayout.compactDefaults),
          onExportSubtitle: null,
        );
        expect(find.byKey(exportKey), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  // 全屏歌词动画（与音乐同一套样式）：四种外观都能摆出、点得动；宿主没接回调时不画。
  for (final MapEntry<String, LyricsPlayerDesign> d in allDesigns.entries) {
    for (final MapEntry<String, Size> s in sizes.entries) {
      testWidgets('${d.key} ${s.key}：歌词动画键可摆出、可点；无回调不画', (
        WidgetTester tester,
      ) async {
        const ValueKey<String> key = ValueKey<String>(
          'lyrics_visualizer_button',
        );
        LyricsControlLayout onTop(LyricsControlLayout base) => _moved(
          exportOnTop(base),
          LyricsControlItem.visualizer,
          LyricsControlSlot.top,
        );
        int opened = 0;
        for (final VoidCallback? open in <VoidCallback?>[
          () => opened++,
          null,
        ]) {
          await pumpExport(
            tester,
            design: d.value,
            size: s.value,
            wide: onTop(LyricsControlLayout.defaults),
            compact: onTop(LyricsControlLayout.compactDefaults),
            onExportSubtitle: null,
            onOpenVisualizer: open,
          );
          expect(find.byKey(key), open == null ? findsNothing : findsOneWidget);
          if (open != null) await tester.tap(find.byKey(key));
          await tester.pump();
        }
        expect(opened, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  for (final MapEntry<String, LyricsPlayerDesign> d in designs.entries) {
    testWidgets('${d.key} narrow：出厂窄屏布局把导出当前字幕摆在播放卡工具条', (
      WidgetTester tester,
    ) async {
      int exports = 0;
      await pumpExport(
        tester,
        design: d.value,
        size: sizes['narrow']!,
        wide: LyricsControlLayout.defaults,
        compact: LyricsControlLayout.compactDefaults,
        onExportSubtitle: () => exports++,
      );
      expect(find.byKey(exportKey), findsOneWidget);
      await tester.tap(find.byKey(exportKey));
      await tester.pump();
      expect(exports, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
