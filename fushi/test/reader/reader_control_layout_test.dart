import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/controls/control_layout.dart';
import 'package:fushi/src/reader/reader_control_layout.dart';
import 'package:fushi/src/reader/reader_control_layout_editor.dart';

void main() {
  group('ReaderControlLayout 模型', () {
    test('宽窗出厂布局（2026-10 精简）：左返回 / 中书名 / 右主操作三颗；中频进「更多」', () {
      final ReaderControlLayout d = ReaderControlLayout.defaults;
      expect(d.itemsIn(ReaderControlSlot.topLeft), <ReaderControlItem>[
        ReaderControlItem.back,
      ]);
      expect(d.itemsIn(ReaderControlSlot.topCenter), <ReaderControlItem>[
        ReaderControlItem.title,
      ]);
      expect(d.itemsIn(ReaderControlSlot.topRight), <ReaderControlItem>[
        ReaderControlItem.navigation,
        ReaderControlItem.audiobook,
        ReaderControlItem.settings,
      ]);
      expect(d.itemsIn(ReaderControlSlot.overflow), <ReaderControlItem>[
        ReaderControlItem.modeToggle,
        ReaderControlItem.statistics,
        ReaderControlItem.gallery,
        ReaderControlItem.fullscreen,
        ReaderControlItem.bookmarks,
        ReaderControlItem.jumpHistory,
        ReaderControlItem.floatingLyric,
      ]);
      // 常驻按钮数（不含书名）= 4：返回 + 三颗主操作。
      final int pinned = <ReaderControlSlot>[
        ReaderControlSlot.topLeft,
        ReaderControlSlot.topRight,
        ReaderControlSlot.bottomLeft,
        ReaderControlSlot.bottomCenter,
        ReaderControlSlot.bottomRight,
      ].fold<int>(0, (int n, ReaderControlSlot s) => n + d.itemsIn(s).length);
      expect(pinned, 4);
      expect(d.hasBottomItems, isFalse);
      expect(d.showsTitle, isTrue);
      // 计时开关、顶栏 / 底栏开关与有声书传输键出厂全在托盘。
      expect(d.core.removedItems, <ReaderControlItem>{
        ReaderControlItem.studyTimer,
        ReaderControlItem.toolbars,
        ReaderControlItem.audiobookPrev,
        ReaderControlItem.audiobookPlayPause,
        ReaderControlItem.audiobookNext,
        ReaderControlItem.audiobookSeekBack,
        ReaderControlItem.audiobookSeekForward,
        ReaderControlItem.audiobookFollow,
      });
    });

    test('窄窗出厂布局：顶部只留返回 + 书名，主操作下沉底部工具栏（4 颗）', () {
      final ReaderControlLayout c = ReaderControlLayout.compactDefaults;
      expect(c.itemsIn(ReaderControlSlot.topLeft), <ReaderControlItem>[
        ReaderControlItem.back,
      ]);
      expect(c.itemsIn(ReaderControlSlot.topRight), isEmpty);
      expect(c.itemsIn(ReaderControlSlot.bottomCenter), <ReaderControlItem>[
        ReaderControlItem.navigation,
        ReaderControlItem.audiobook,
        ReaderControlItem.settings,
        ReaderControlItem.statistics,
      ]);
      expect(c.itemsIn(ReaderControlSlot.overflow), <ReaderControlItem>[
        ReaderControlItem.modeToggle,
        ReaderControlItem.gallery,
        ReaderControlItem.fullscreen,
        ReaderControlItem.bookmarks,
        ReaderControlItem.jumpHistory,
        ReaderControlItem.floatingLyric,
      ]);
      expect(c.hasBottomItems, isTrue);
    });

    test('存量自定义布局（2026-09 旧出厂形态）解码原样保留，不被新出厂表改写', () {
      // 旧出厂布局被用户存下来的 JSON（每颗按钮都显式在槽或 removed 里）。
      const String legacy =
          '{"version":1,"slots":{'
          '"topLeft":["back","modeToggle","navigation","gallery","statistics"],'
          '"topCenter":["title"],'
          '"topRight":["audiobook","fullscreen","settings"],'
          '"bottomLeft":[],"bottomCenter":[],"bottomRight":[]},'
          '"removed":["studyTimer","toolbars","audiobookPrev",'
          '"audiobookPlayPause","audiobookNext","audiobookSeekBack",'
          '"audiobookSeekForward","audiobookFollow"]}';
      final ReaderControlLayout d = ReaderControlLayout.decode(legacy);
      expect(d.itemsIn(ReaderControlSlot.topLeft), <ReaderControlItem>[
        ReaderControlItem.back,
        ReaderControlItem.modeToggle,
        ReaderControlItem.navigation,
        ReaderControlItem.gallery,
        ReaderControlItem.statistics,
      ]);
      expect(d.itemsIn(ReaderControlSlot.topRight), <ReaderControlItem>[
        ReaderControlItem.audiobook,
        ReaderControlItem.fullscreen,
        ReaderControlItem.settings,
      ]);
      // 旧 JSON 里没有「书签」（2026-10）、「跳转记录」（2026-11）与「悬浮字幕」
      // （2026-12）键：按出厂表回填到「更多」，其余按钮一颗不动。
      expect(d.itemsIn(ReaderControlSlot.overflow), <ReaderControlItem>[
        ReaderControlItem.bookmarks,
        ReaderControlItem.jumpHistory,
        ReaderControlItem.floatingLyric,
      ]);
      // 往返不漂。
      expect(ReaderControlLayout.decode(d.encode()), d);
    });

    test('书签键：出厂在「更多」；存量布局缺它时宽 / 窄窗都回填到「更多」', () {
      expect(
        ReaderControlLayout.defaults.core.slotOf(ReaderControlItem.bookmarks),
        ReaderControlSlot.overflow,
      );
      expect(
        ReaderControlLayout.compactDefaults.core.slotOf(
          ReaderControlItem.bookmarks,
        ),
        ReaderControlSlot.overflow,
      );
      // 存过的自定义布局（显式列了别的按钮、没有 bookmarks）解码。
      const String stored =
          '{"version":1,"slots":{'
          '"topLeft":["back"],"topCenter":["title"],'
          '"topRight":["navigation","audiobook","settings"],'
          '"overflow":["gallery"]}}';
      final ReaderControlLayout wide = ReaderControlLayout.decode(stored);
      // 用户显式放的按钮原位不动，缺席的书签键回填进「更多」。
      expect(
        wide.itemsIn(ReaderControlSlot.overflow).first,
        ReaderControlItem.gallery,
      );
      expect(
        wide.core.slotOf(ReaderControlItem.bookmarks),
        ReaderControlSlot.overflow,
      );
      expect(wide.itemsIn(ReaderControlSlot.topRight), <ReaderControlItem>[
        ReaderControlItem.navigation,
        ReaderControlItem.audiobook,
        ReaderControlItem.settings,
      ]);
      final ReaderControlLayout compact = ReaderControlLayout.decode(
        stored,
        fallback: ReaderControlLayout.compactDefaults,
      );
      expect(
        compact.core.slotOf(ReaderControlItem.bookmarks),
        ReaderControlSlot.overflow,
      );
      // 用户把它移出（removed）后不再回填。
      final ReaderControlLayout removed = ReaderControlLayout.decode(
        '{"version":1,"slots":{"topLeft":["back"],"topRight":["settings"]},'
        '"removed":["bookmarks"]}',
      );
      expect(removed.core.removedItems, contains(ReaderControlItem.bookmarks));
      // 可以拖去顶栏 / 底栏，但不能进顶栏中间。
      expect(
        ReaderControlItem.bookmarks.canMoveToSlot(ReaderControlSlot.topRight),
        isTrue,
      );
      expect(
        ReaderControlItem.bookmarks.canMoveToSlot(ReaderControlSlot.topCenter),
        isFalse,
      );
    });

    test('跳转记录键（拍板台 ymMpf0raAu）：出厂在「更多」，存量布局缺它时回填，可拖去顶栏 / 底栏', () {
      for (final ReaderControlLayout base in <ReaderControlLayout>[
        ReaderControlLayout.defaults,
        ReaderControlLayout.compactDefaults,
      ]) {
        expect(
          base.core.slotOf(ReaderControlItem.jumpHistory),
          ReaderControlSlot.overflow,
        );
      }
      // 存过的自定义布局（改造前的 JSON 不认识这颗）：宽 / 窄窗都回填进「更多」，
      // 用户放好的按钮原位不动。
      const String stored =
          '{"version":1,"slots":{'
          '"topLeft":["back"],"topCenter":["title"],'
          '"topRight":["navigation","audiobook","settings"],'
          '"overflow":["gallery","bookmarks"]}}';
      for (final ReaderControlLayout? fallback in <ReaderControlLayout?>[
        null,
        ReaderControlLayout.compactDefaults,
      ]) {
        final ReaderControlLayout l = ReaderControlLayout.decode(
          stored,
          fallback: fallback,
        );
        expect(
          l.core.slotOf(ReaderControlItem.jumpHistory),
          ReaderControlSlot.overflow,
        );
        expect(
          l.itemsIn(ReaderControlSlot.overflow).take(2),
          <ReaderControlItem>[
            ReaderControlItem.gallery,
            ReaderControlItem.bookmarks,
          ],
        );
        expect(l.itemsIn(ReaderControlSlot.topRight), <ReaderControlItem>[
          ReaderControlItem.navigation,
          ReaderControlItem.audiobook,
          ReaderControlItem.settings,
        ]);
      }
      // 用户把它拖到顶栏右侧：持久化往返保留位置。
      final ReaderControlLayout moved = ReaderControlLayout.decode(
        '{"version":1,"slots":{'
        '"topLeft":["back"],"topCenter":["title"],'
        '"topRight":["jumpHistory","settings"]}}',
      );
      // JSON 里缺席的其它按钮按出厂表回填（导航 / 有声书接在后面），
      // 用户放的两颗在前、顺序不变。
      expect(
        moved.itemsIn(ReaderControlSlot.topRight).take(2),
        <ReaderControlItem>[
          ReaderControlItem.jumpHistory,
          ReaderControlItem.settings,
        ],
      );
      expect(ReaderControlLayout.decode(moved.encode()), moved);
      // 移出（removed）后不再回填。
      final ReaderControlLayout removed = ReaderControlLayout.decode(
        '{"version":1,"slots":{"topLeft":["back"],"topRight":["settings"]},'
        '"removed":["jumpHistory"]}',
      );
      expect(
        removed.core.removedItems,
        contains(ReaderControlItem.jumpHistory),
      );
      for (final ReaderControlSlot slot in <ReaderControlSlot>[
        ReaderControlSlot.topLeft,
        ReaderControlSlot.topRight,
        ReaderControlSlot.bottomLeft,
        ReaderControlSlot.bottomCenter,
        ReaderControlSlot.bottomRight,
        ReaderControlSlot.overflow,
        ReaderControlSlot.hidden,
      ]) {
        expect(ReaderControlItem.jumpHistory.canMoveToSlot(slot), isTrue);
      }
      expect(
        ReaderControlItem.jumpHistory.canMoveToSlot(
          ReaderControlSlot.topCenter,
        ),
        isFalse,
      );
    });

    test('悬浮字幕键（反馈 dtjK3Qx_ol）：出厂在「更多」，存量布局缺它时回填，可拖去顶栏 / 底栏', () {
      for (final ReaderControlLayout base in <ReaderControlLayout>[
        ReaderControlLayout.defaults,
        ReaderControlLayout.compactDefaults,
      ]) {
        expect(
          base.core.slotOf(ReaderControlItem.floatingLyric),
          ReaderControlSlot.overflow,
        );
        // 存过的自定义布局（改造前的 JSON 不认识这颗）：回填进「更多」。
        final ReaderControlLayout stored = ReaderControlLayout.decode(
          '{"version":1,"slots":{"topLeft":["back"],"topCenter":["title"],'
          '"topRight":["settings"]}}',
          fallback: base,
        );
        expect(
          stored.core.slotOf(ReaderControlItem.floatingLyric),
          ReaderControlSlot.overflow,
        );
      }
      // 用户把它拖到底栏：持久化往返保留位置。
      final ReaderControlLayout moved = ReaderControlLayout.decode(
        '{"version":1,"slots":{'
        '"topLeft":["back"],"topCenter":["title"],"topRight":["settings"],'
        '"bottomCenter":["floatingLyric"]}}',
      );
      expect(
        moved.core.slotOf(ReaderControlItem.floatingLyric),
        ReaderControlSlot.bottomCenter,
      );
      expect(ReaderControlLayout.decode(moved.encode()), moved);
      // 移出（removed）后不再回填。
      final ReaderControlLayout removed = ReaderControlLayout.decode(
        '{"version":1,"slots":{"topLeft":["back"],"topRight":["settings"]},'
        '"removed":["floatingLyric"]}',
      );
      expect(
        removed.core.removedItems,
        contains(ReaderControlItem.floatingLyric),
      );
      expect(ReaderControlItem.floatingLyric.isAudiobookTransport, isFalse);
    });

    test('返回不进「更多」；其余按钮可进；书名只在顶栏中间', () {
      expect(
        ReaderControlItem.back.canMoveToSlot(ReaderControlSlot.overflow),
        isFalse,
      );
      expect(
        ReaderControlItem.gallery.canMoveToSlot(ReaderControlSlot.overflow),
        isTrue,
      );
      expect(
        ReaderControlItem.settings.canMoveToSlot(ReaderControlSlot.overflow),
        isTrue,
      );
      expect(
        ReaderControlItem.title.canMoveToSlot(ReaderControlSlot.overflow),
        isFalse,
      );
    });

    test('decode 的 fallback：窄窗缺席按钮按窄窗出厂位置回填', () {
      final ReaderControlLayout c = ReaderControlLayout.decode(
        '{"version":1,"slots":{"topLeft":["back"]}}',
        fallback: ReaderControlLayout.compactDefaults,
      );
      expect(
        c.core.slotOf(ReaderControlItem.navigation),
        ReaderControlSlot.bottomCenter,
      );
      expect(
        ReaderControlLayout.decode(
          '',
          fallback: ReaderControlLayout.compactDefaults,
        ),
        ReaderControlLayout.compactDefaults,
      );
    });

    test('专注模式键已删除：存过它的布局解码时丢弃，其余按钮原位', () {
      final ReaderControlLayout stale = ReaderControlLayout.decode(
        '{"version":1,"slots":{"topLeft":["back"],'
        '"topRight":["audiobook","fullscreen","focusMode","settings"]}}',
      );
      // JSON 里缺席的按钮（navigation）按当前出厂位置回填到其后。
      expect(stale.itemsIn(ReaderControlSlot.topRight), <ReaderControlItem>[
        ReaderControlItem.audiobook,
        ReaderControlItem.fullscreen,
        ReaderControlItem.settings,
        ReaderControlItem.navigation,
      ]);
      // 新增的顶栏 / 底栏开关按出厂位置（托盘）补进来，不会冒到顶栏上。
      expect(stale.core.removedItems, contains(ReaderControlItem.toolbars));
    });

    test('栏关掉后悬浮球必带：返回 / 设置（布局必需项）+ 开回栏的键', () {
      expect(kReaderToolbarsTakeoverItems, <ReaderControlItem>[
        ReaderControlItem.back,
        ReaderControlItem.settings,
        ReaderControlItem.toolbars,
      ]);
      for (final ReaderControlItem item in ReaderControlItem.values) {
        if (item.pinnedRequired) {
          expect(
            kReaderToolbarsTakeoverItems,
            contains(item),
            reason: '${item.storageValue} 是栏的必需项，栏没了就只能在球上',
          );
        }
      }
    });

    test('传输键可进顶栏 / 底栏；旧布局里的悬浮球槽解码时丢弃，按钮回落出厂位置', () {
      expect(
        ReaderControlItem.audiobookPrev.canMoveToSlot(
          ReaderControlSlot.topLeft,
        ),
        isTrue,
      );
      expect(
        ReaderControlItem.audiobookPrev.canMoveToSlot(
          ReaderControlSlot.topCenter,
        ),
        isFalse,
      );
      for (final ReaderControlItem i in ReaderControlItem.values) {
        expect(
          i.isAudiobookTransport,
          i.recoverySlot == ReaderControlSlot.bottomCenter,
          reason: '$i：传输键 ⟺ 回落槽是底栏中间',
        );
      }
      // 悬浮球槽已移出按钮布局（设置 → 悬浮球 是唯一入口）：旧 JSON 里的
      // floatingBall 槽按未知槽丢弃，里面的按钮回到出厂位置。
      final ReaderControlLayout legacy = ReaderControlLayout.decode(
        '{"version":1,"slots":{"topLeft":["back"],"topRight":["settings"],'
        '"floatingBall":["gallery","audiobookPrev"]}}',
      );
      expect(
        legacy.itemsIn(ReaderControlSlot.overflow),
        contains(ReaderControlItem.gallery),
      );
      expect(
        legacy.core.removedItems,
        contains(ReaderControlItem.audiobookPrev),
      );
    });

    test('encode / decode 往返；空 / 坏 JSON 回出厂', () {
      final ReaderControlLayout moved = ReaderControlLayout.fromCore(
        ReaderControlLayout.defaults.core
            .moveItem(ReaderControlItem.gallery, ReaderControlSlot.bottomRight)
            .moveItem(ReaderControlItem.fullscreen, ReaderControlSlot.hidden),
      );
      final String json = moved.encode();
      final Map<String, dynamic> raw = jsonDecode(json) as Map<String, dynamic>;
      expect(raw['version'], 1);
      expect((raw['slots'] as Map)['bottomRight'], <String>['gallery']);
      // 出厂就在托盘的三颗传输键也在 removed 里，这里只钉本次移除的那颗。
      expect(raw['removed'], contains('fullscreen'));
      final ReaderControlLayout back = ReaderControlLayout.decode(json);
      expect(back, moved);
      expect(back.hasBottomItems, isTrue);
      expect(back.core.removedItems, contains(ReaderControlItem.fullscreen));

      expect(ReaderControlLayout.decode(''), ReaderControlLayout.defaults);
      expect(
        ReaderControlLayout.decode('not json'),
        ReaderControlLayout.defaults,
      );
      expect(
        ReaderControlLayout.decode('{"version":1}'),
        ReaderControlLayout.defaults,
      );
      expect(
        ReaderControlLayout.decode('{"version":1,"slots":{}}'),
        ReaderControlLayout.defaults,
        reason: '一个可见按钮都没有 → 出厂',
      );
    });

    test('返回 / 设置是必需项：移到 hidden 被驳回并回落原槽', () {
      final ControlLayout<ReaderControlSlot, ReaderControlItem> core =
          ReaderControlLayout.defaults.core;
      expect(
        ReaderControlItem.back.canMoveToSlot(ReaderControlSlot.hidden),
        isFalse,
      );
      expect(
        ReaderControlItem.settings.canMoveToSlot(ReaderControlSlot.hidden),
        isFalse,
      );
      final ControlLayout<ReaderControlSlot, ReaderControlItem> after = core
          .moveItem(ReaderControlItem.back, ReaderControlSlot.hidden);
      expect(
        after.slotOf(ReaderControlItem.back),
        isNot(ReaderControlSlot.hidden),
      );
      // 直接在持久化里把它写进 removed 也不生效。
      final ReaderControlLayout decoded = ReaderControlLayout.decode(
        '{"version":1,"slots":{"topRight":["settings"]},"removed":["back"]}',
      );
      expect(
        decoded.core.slotOf(ReaderControlItem.back),
        isNot(ReaderControlSlot.hidden),
      );
    });

    test('顶栏中间只收书名；书名只去顶栏中间（后置归一化兜底）', () {
      expect(
        ReaderControlItem.title.canMoveToSlot(ReaderControlSlot.topCenter),
        isTrue,
      );
      expect(
        ReaderControlItem.title.canMoveToSlot(ReaderControlSlot.topLeft),
        isFalse,
      );
      expect(
        ReaderControlItem.title.canMoveToSlot(ReaderControlSlot.hidden),
        isTrue,
        reason: '书名可以移出',
      );
      expect(
        ReaderControlItem.gallery.canMoveToSlot(ReaderControlSlot.topCenter),
        isFalse,
      );
      // 坏持久化：别的按钮写进 topCenter、书名写进 topLeft → 归一化各回其位。
      final ReaderControlLayout decoded = ReaderControlLayout.decode(
        '{"version":1,"slots":{"topCenter":["gallery","title"],'
        '"topLeft":["back","title"],"topRight":["settings"]}}',
      );
      expect(decoded.itemsIn(ReaderControlSlot.topCenter), <ReaderControlItem>[
        ReaderControlItem.title,
      ]);
      expect(
        decoded.itemsIn(ReaderControlSlot.topLeft),
        isNot(contains(ReaderControlItem.title)),
      );
      expect(
        decoded.core.slotOf(ReaderControlItem.gallery),
        ReaderControlLayout.defaults.core.slotOf(ReaderControlItem.gallery),
        reason: '误进中槽的按钮解码时被拒，按出厂位置回填',
      );
    });

    test('槽位 / 按钮 storageValue 与枚举名一致（持久化契约）', () {
      for (final ReaderControlSlot s in ReaderControlSlot.values) {
        expect(s.storageValue, s.name);
      }
      for (final ReaderControlItem i in ReaderControlItem.values) {
        expect(i.storageValue, i.name);
        expect(ReaderControlItem.fromStorage(i.name), i);
      }
    });
  });

  group('ReaderControlLayoutEditor', () {
    testWidgets('渲染舞台七槽（含悬浮球）+ 调色板 + 托盘，宽窄两档不溢出', (WidgetTester tester) async {
      for (final double width in <double>[900, 360]) {
        tester.view.physicalSize = Size(width, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        ReaderControlLayout? changed;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: ReaderControlLayoutEditor(
                  layout: ReaderControlLayout.defaults,
                  onLayoutChanged: (ReaderControlLayout l) async => changed = l,
                  isTouchControls: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'width=$width');
        expect(
          find.byKey(const ValueKey<String>('reader-control-editor-preview')),
          findsOneWidget,
        );
        for (final ReaderControlSlot slot in ReaderControlSlot.editableSlots) {
          expect(
            find.byKey(
              ValueKey<String>('reader-control-edit-slot-${slot.name}'),
            ),
            findsOneWidget,
            reason: 'slot ${slot.name} @ $width',
          );
        }
        expect(changed, isNull);
      }
    });

    test('图标 / 文案表覆盖全部按钮与槽位（switch 穷尽，编译期即钉）', () {
      for (final ReaderControlItem i in ReaderControlItem.values) {
        expect(readerControlItemIcon(i), isA<IconData>());
      }
      expect(ReaderControlSlot.editableSlots, hasLength(7));
      for (final ReaderControlSlot s in ReaderControlSlot.values) {
        expect(readerControlSlotLabel(s), isNotEmpty);
      }
    });
  });
}
