import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/controls/control_layout.dart';
import 'package:fushi/src/reader/reader_status_bar.dart';
import 'package:fushi/src/reader/reader_status_bar_actions.dart';
import 'package:fushi/src/reader/reader_status_bar_layout.dart';
import 'package:fushi/src/reader/reader_status_bar_layout_editor.dart';
import 'package:fushi/src/reader/reader_status_footer.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';

/// 常驻页眉 / 页脚（反馈 JONk4qmF8V）：布局模型、读数文案、页脚并入读数胶囊、
/// 设置页编辑器。
void main() {
  group('ReaderStatusBarLayout', () {
    test('defaults show nothing (老用户升级后与现在一样)', () {
      final ReaderStatusBarLayout layout = ReaderStatusBarLayout.defaults;
      expect(layout.hasHeader, isFalse);
      expect(layout.hasFooter, isFalse);
      for (final ReaderStatusBarItem item in ReaderStatusBarItem.values) {
        expect(layout.shows(item), isFalse, reason: '$item 默认不显示');
      }
      expect(ReaderStatusBarLayout.decode(''), layout);
      expect(ReaderStatusBarLayout.decode('not json'), layout);
      expect(ReaderStatusBarLayout.decode('[1,2]'), layout);
    });

    test('encode / decode round-trips slot order', () {
      final ReaderStatusBarLayout layout = ReaderStatusBarLayout.fromSlots(
        const <ReaderStatusBarSlot, List<ReaderStatusBarItem>>{
          ReaderStatusBarSlot.headerLeft: <ReaderStatusBarItem>[
            ReaderStatusBarItem.chapterTitle,
          ],
          ReaderStatusBarSlot.headerRight: <ReaderStatusBarItem>[
            ReaderStatusBarItem.bookTitle,
          ],
          ReaderStatusBarSlot.footerLeft: <ReaderStatusBarItem>[
            ReaderStatusBarItem.battery,
            ReaderStatusBarItem.clock,
          ],
          ReaderStatusBarSlot.footerCenter: <ReaderStatusBarItem>[
            ReaderStatusBarItem.chapterPage,
          ],
        },
      );
      final ReaderStatusBarLayout decoded = ReaderStatusBarLayout.decode(
        layout.encode(),
      );
      expect(decoded, layout);
      expect(decoded.hasHeader, isTrue);
      expect(decoded.hasFooter, isTrue);
      expect(
        decoded.itemsIn(ReaderStatusBarSlot.footerLeft),
        <ReaderStatusBarItem>[
          ReaderStatusBarItem.battery,
          ReaderStatusBarItem.clock,
        ],
      );
      expect(decoded.shows(ReaderStatusBarItem.bookProgress), isFalse);
    });

    test('an item lives in one slot only (拖到别处 = 移动)', () {
      final ReaderStatusBarLayout layout = ReaderStatusBarLayout.fromSlots(
        const <ReaderStatusBarSlot, List<ReaderStatusBarItem>>{
          ReaderStatusBarSlot.headerLeft: <ReaderStatusBarItem>[
            ReaderStatusBarItem.clock,
          ],
          ReaderStatusBarSlot.footerRight: <ReaderStatusBarItem>[
            ReaderStatusBarItem.clock,
          ],
        },
      );
      expect(layout.itemsIn(ReaderStatusBarSlot.headerLeft), <Object>[
        ReaderStatusBarItem.clock,
      ]);
      expect(layout.itemsIn(ReaderStatusBarSlot.footerRight), isEmpty);

      final ControlLayout<ReaderStatusBarSlot, ReaderStatusBarItem> moved =
          layout.core.moveDraggedItem(
            const ControlDragData<ReaderStatusBarSlot, ReaderStatusBarItem>(
              item: ReaderStatusBarItem.clock,
              sourceSlot: ReaderStatusBarSlot.headerLeft,
              sourceIndex: 0,
            ),
            ReaderStatusBarSlot.footerCenter,
          );
      final ReaderStatusBarLayout next = ReaderStatusBarLayout.fromCore(moved);
      expect(next.hasHeader, isFalse);
      expect(next.itemsIn(ReaderStatusBarSlot.footerCenter), <Object>[
        ReaderStatusBarItem.clock,
      ]);
    });
  });

  group('readerStatusBarItemText', () {
    ReaderStatusBarData data({
      ReaderViewMode viewMode = ReaderViewMode.paginated,
      int? battery,
    }) => ReaderStatusBarData(
      now: DateTime(2026, 11, 26, 21, 7),
      viewMode: viewMode,
      batteryLevel: battery,
      chapterTitle: '第一章　吾輩は猫である',
      bookTitle: '吾輩は猫である',
      chapterPage: 12,
      chapterPageTotal: 38,
      chapterChars: 420,
      chapterCharsTotal: 1000,
      bookChars: 37000,
      bookCharsTotal: 100000,
    );

    test('formats every item', () {
      final ReaderStatusBarData d = data(battery: 78);
      String? text(ReaderStatusBarItem item) =>
          readerStatusBarItemText(item, d);
      expect(text(ReaderStatusBarItem.clock), '21:07');
      expect(text(ReaderStatusBarItem.battery), '78%');
      expect(text(ReaderStatusBarItem.chapterTitle), '第一章　吾輩は猫である');
      expect(text(ReaderStatusBarItem.bookTitle), '吾輩は猫である');
      expect(text(ReaderStatusBarItem.chapterPage), '12 / 38');
      expect(text(ReaderStatusBarItem.chapterProgress), contains('42'));
      expect(text(ReaderStatusBarItem.chapterChars), '420 / 1,000');
      expect(text(ReaderStatusBarItem.bookProgress), '37.0%');
      expect(text(ReaderStatusBarItem.bookChars), '37,000 / 100,000');
    });

    test('clock formatter is injectable (阅读器按系统 12 / 24 小时制)', () {
      expect(
        readerStatusBarItemText(
          ReaderStatusBarItem.clock,
          data(),
          formatClock: (DateTime d) => '${d.hour - 12}:07 PM',
        ),
        '9:07 PM',
      );
    });

    // 三种 view mode 逐一覆盖（拍板台 JONk4qmF8V：paginated / continuous / vn 都要
    // 有确定的页码语义）。只有分页有页；连续与 VN 与 JS 引擎同一口径（core.js
    // `R.unpagedSemantics`），页码项改画本章进度而不是留空。
    test('only paginated mode has pages', () {
      expect(ReaderViewMode.paginated.hasPages, isTrue);
      expect(ReaderViewMode.continuous.hasPages, isFalse);
      expect(ReaderViewMode.vn.hasPages, isFalse);
    });

    for (final ReaderViewMode mode in ReaderViewMode.values) {
      test('${mode.storedName}: chapter page item has a definite reading', () {
        final ReaderStatusBarData d = data(viewMode: mode);
        final String? page = readerStatusBarItemText(
          ReaderStatusBarItem.chapterPage,
          d,
        );
        expect(page, isNotNull, reason: '${mode.storedName} 不能画成空白');
        if (mode.hasPages) {
          expect(page, '12 / 38');
        } else {
          expect(
            page,
            readerStatusBarItemText(ReaderStatusBarItem.chapterProgress, d),
          );
        }
        // 其余读数与 view mode 无关：三种模式逐字相同。
        for (final ReaderStatusBarItem item in ReaderStatusBarItem.values) {
          if (item == ReaderStatusBarItem.chapterPage) continue;
          expect(
            readerStatusBarItemText(item, d),
            readerStatusBarItemText(item, data()),
            reason: '${mode.storedName} / $item',
          );
        }
      });
    }

    test('missing data draws nothing instead of a placeholder', () {
      final ReaderStatusBarData empty = ReaderStatusBarData(
        now: DateTime(2026),
        viewMode: ReaderViewMode.paginated,
      );
      for (final ReaderStatusBarItem item in ReaderStatusBarItem.values) {
        if (item == ReaderStatusBarItem.clock) continue;
        expect(readerStatusBarItemText(item, empty), isNull, reason: '$item');
      }
    });

    test('slot text joins items in slot order', () {
      final ReaderStatusBarLayout layout = ReaderStatusBarLayout.fromSlots(
        const <ReaderStatusBarSlot, List<ReaderStatusBarItem>>{
          ReaderStatusBarSlot.footerLeft: <ReaderStatusBarItem>[
            ReaderStatusBarItem.clock,
            ReaderStatusBarItem.battery,
          ],
        },
      );
      expect(
        readerStatusBarSlotText(
          layout,
          ReaderStatusBarSlot.footerLeft,
          data(battery: 50),
        ),
        '21:07 50%',
      );
      expect(
        readerStatusBarSlotText(layout, ReaderStatusBarSlot.footerLeft, data()),
        '21:07',
        reason: '拿不到电量时只画时间',
      );
      expect(
        readerStatusBarSlotText(layout, ReaderStatusBarSlot.headerLeft, data()),
        isNull,
      );
    });
  });

  group('footer integration', () {
    test('footer slot items enable the footer even with readouts off', () {
      expect(
        readerStatusFooterEnabled(
          desktop: false,
          lyricsMode: false,
          showTimer: false,
          showProgress: false,
          showChars: false,
          showSpeed: false,
          hasSlotItems: true,
        ),
        isTrue,
      );
      expect(
        readerStatusFooterEnabled(
          desktop: false,
          lyricsMode: false,
          showTimer: false,
          showProgress: false,
          showChars: false,
          showSpeed: false,
        ),
        isFalse,
      );
    });

    Widget host({
      ({String? start, String? center, String? end})? slots,
      bool floating = false,
      bool showTimer = true,
      bool showProgress = true,
      ReaderStatusBarRowGestures gestures = ReaderStatusBarRowGestures.none,
      VoidCallback? onTap,
    }) => MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: ReaderStatusFooter(
            sessionTotals: () => (durationMs: 42000, chars: 0, active: true),
            currentChars: 37,
            totalChars: 100,
            showTimer: showTimer,
            showProgress: showProgress,
            showChars: false,
            showSpeed: false,
            textColor: Colors.white,
            backgroundColor: Colors.black,
            floating: floating,
            slotTexts: slots,
            slotGestures: gestures,
            onTap: onTap,
          ),
        ),
      ),
    );

    testWidgets('slot texts share one row with the readouts (不出现两条)', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(slots: (start: '21:07', center: '12 / 38', end: '本章 42%')),
      );
      expect(find.text('21:07'), findsOneWidget);
      expect(find.text('12 / 38'), findsOneWidget);
      expect(find.text('本章 42%'), findsOneWidget);
      expect(find.text('0:42'), findsOneWidget, reason: '读数胶囊仍在');
      expect(find.text('37.0%'), findsOneWidget);
      final double rowY = tester.getCenter(find.text('21:07')).dy;
      expect(tester.getCenter(find.text('0:42')).dy, closeTo(rowY, 1));
      expect(
        tester.getCenter(find.text('本章 42%')).dx,
        lessThan(tester.getCenter(find.text('0:42')).dx),
        reason: '右槽文字贴在读数左边',
      );
      expect(
        tester.getCenter(find.text('21:07')).dx,
        lessThan(tester.getCenter(find.text('12 / 38')).dx),
      );
    });

    testWidgets('bound zones run their action; unbound ones keep the bar tap', (
      WidgetTester tester,
    ) async {
      final List<String> log = <String>[];
      await tester.pumpWidget(
        host(
          slots: (start: '21:07', center: '12 / 38', end: '本章 42%'),
          onTap: () => log.add('bar'),
          gestures: ReaderStatusBarRowGestures(
            start: ReaderStatusBarZoneHandlers(
              onTap: () => log.add('start.tap'),
            ),
            center: ReaderStatusBarZoneHandlers(
              onLongPress: () => log.add('center.long'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('21:07'));
      expect(log, <String>['start.tap']);
      log.clear();
      // 中格只绑了长按：点按照旧落到整条栏（唤出 / 收起控制栏）。
      await tester.tap(find.text('12 / 38'));
      expect(log, <String>['bar']);
      log.clear();
      await tester.longPress(find.text('12 / 38'));
      expect(log, <String>['center.long']);
      log.clear();
      // 右格没绑：点文字落到整条栏；点读数胶囊仍是它自己的停表键。
      await tester.tap(find.text('本章 42%'));
      expect(log, <String>['bar']);
    });

    testWidgets('floating style keeps the readouts in their pill', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(slots: (start: '21:07', center: null, end: null), floating: true),
      );
      expect(find.text('21:07'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('fushi_status_footer_pill')),
        findsOneWidget,
      );
    });

    testWidgets('readouts off: only the slot texts are drawn', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(
          slots: (start: '21:07', center: null, end: null),
          floating: true,
          showTimer: false,
          showProgress: false,
        ),
      );
      expect(find.text('21:07'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('fushi_status_footer_pill')),
        findsNothing,
      );
    });
  });

  group('editor', () {
    testWidgets('drag-and-drop editor shows header + footer slots', (
      WidgetTester tester,
    ) async {
      ReaderStatusBarLayout? written;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ReaderStatusBarLayoutEditor(
                layout: ReaderStatusBarLayout.defaults,
                onLayoutChanged: (ReaderStatusBarLayout l) => written = l,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('reader-status-bar-editor-preview')),
        findsOneWidget,
      );
      for (final ReaderStatusBarSlot slot in <ReaderStatusBarSlot>[
        ...ReaderStatusBarSlot.headerSlots,
        ...ReaderStatusBarSlot.footerSlots,
      ]) {
        expect(
          find.byKey(
            ValueKey<String>(
              'reader-status-bar-edit-slot-${slot.storageValue}',
            ),
          ),
          findsOneWidget,
          reason: '$slot 放置区',
        );
      }
      expect(written, isNull);
    });
  });

  group('ReaderStatusBarActions', () {
    test('defaults bind nothing and round-trip through JSON', () {
      expect(ReaderStatusBarActions.defaults.isEmpty, isTrue);
      expect(ReaderStatusBarActions.defaults.encode(), '');
      final ReaderStatusBarActions actions = ReaderStatusBarActions.defaults
          .withAction(
            ReaderStatusBarSlot.footerLeft,
            ReaderStatusBarGesture.tap,
            ShortcutAction.readerOpenNavigation,
          )
          .withAction(
            ReaderStatusBarSlot.headerRight,
            ReaderStatusBarGesture.longPress,
            ShortcutAction.audiobookPlayPause,
          );
      final ReaderStatusBarActions back = ReaderStatusBarActions.decode(
        actions.encode(),
      );
      expect(back, actions);
      expect(
        back.actionFor(
          ReaderStatusBarSlot.footerLeft,
          ReaderStatusBarGesture.tap,
        ),
        ShortcutAction.readerOpenNavigation,
      );
      expect(
        back.actionFor(
          ReaderStatusBarSlot.footerLeft,
          ReaderStatusBarGesture.longPress,
        ),
        isNull,
      );
      expect(
        back
            .withAction(
              ReaderStatusBarSlot.footerLeft,
              ReaderStatusBarGesture.tap,
              null,
            )
            .withAction(
              ReaderStatusBarSlot.headerRight,
              ReaderStatusBarGesture.longPress,
              null,
            ),
        ReaderStatusBarActions.defaults,
      );
    });

    test('decode drops bad JSON, unknown zones and unbindable actions', () {
      expect(
        ReaderStatusBarActions.decode('nope'),
        ReaderStatusBarActions.defaults,
      );
      final ReaderStatusBarActions d = ReaderStatusBarActions.decode(
        '{"footer_left.tap":"reader_open_menu",'
        '"hidden.tap":"reader_open_menu",'
        '"header_left.tap":"no_such_action",'
        '"header_center.tap":"reader_lookup_at_cursor",'
        '"footer_right.long_press":"video_toggle_play_pause"}',
      );
      expect(
        d.actionFor(ReaderStatusBarSlot.footerLeft, ReaderStatusBarGesture.tap),
        ShortcutAction.readerOpenMenu,
      );
      expect(
        d.encode(),
        '{"footer_left.tap":"reader_open_menu"}',
        reason: '其余逐项丢弃',
      );
    });

    // 机制守卫：可绑动作取自阅读器 / 有声书 scope，新增动作自动进选择器；每个可绑
    // 动作都必须在阅读器执行体 `_executeShortcutAction` 里有自己的分支，否则绑了
    // 什么都不会发生（落进 default 被忽略）。
    test('every bindable action has a branch in the reader executor', () {
      final String executor = File(
        'lib/src/pages/implementations/reader_fushi/caret.part.dart',
      ).readAsStringSync();
      final List<ShortcutAction> bindable = readerStatusBarBindableActions();
      expect(bindable, contains(ShortcutAction.readerPageForward));
      expect(bindable, isNot(contains(ShortcutAction.readerLookupAtCursor)));
      for (final ShortcutAction action in bindable) {
        expect(
          executor.contains('case ShortcutAction.${action.name}:'),
          isTrue,
          reason: '${action.name} 可绑到页眉页脚，但执行体没有分支',
        );
      }
    });
  });
}
