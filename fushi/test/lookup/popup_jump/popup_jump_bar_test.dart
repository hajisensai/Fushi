import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_controller.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_state.dart';
import 'package:fushi/src/lookup/popup_nav_options.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:material_ui/material_ui.dart';

/// 替网页占位：像弹窗 WebView 那样登记进外壳；[mounts] 数它的 State 建过几次。
class _FakePage extends StatefulWidget {
  const _FakePage({required this.source, required this.onMount});

  final PopupJumpSource source;
  final VoidCallback onMount;

  @override
  State<_FakePage> createState() => _FakePageState();
}

class _FakePageState extends State<_FakePage> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    widget.source.bind(PopupJumpScope.maybeOf(context));
  }

  @override
  void dispose() {
    widget.source.bind(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const ColoredBox(color: Colors.white);
}

class _Harness {
  _Harness({
    PopupNavDisplay display = PopupNavDisplay.bar,
    Set<PopupNavGroup>? groups,
    bool touch = false,
    double size = 1,
    PopupJumpState? state,
  }) {
    source
      ..update(state: state ?? states(), active: true)
      ..pageReady(
        PopupJumpConfig(
          display: display,
          touch: touch,
          size: size,
          groups: groups ?? PopupNavGroup.values.toSet(),
        ),
      );
  }

  final List<String> js = <String>[];
  final List<int> saved = <int>[];
  int barrierTaps = 0;
  int mounts = 0;

  late final PopupJumpSource source = PopupJumpSource(
    runJs: js.add,
    evalJs: (String source) async {
      js.add(source);
      return jsonEncode(<Object?>[
        for (int i = 0; i < this.source.state.entryTotal; i++)
          <String, Object?>{
            'term': '語$i',
            'reading': 'ご$i',
            'dicts': 3,
            'gloss': '意味$i',
          },
      ]);
    },
    savePosition: (int value) async => saved.add(value),
  );

  List<String> get jumps =>
      js.where((String s) => s.contains('fushiPopupJump')).toList();

  static PopupJumpState states({
    int dictionaries = 8,
    int index = 1,
    int entries = 5,
  }) => PopupJumpState(
    visible: true,
    dictIndex: index,
    dictTotal: dictionaries,
    entryIndex: 1,
    entryTotal: entries,
    can: PopupJumpCommand.values.toSet(),
    dictionaries: <PopupJumpDictionary>[
      for (int i = 0; i < dictionaries; i++)
        PopupJumpDictionary(name: '辞書$i', onScreen: i == index + 1),
    ],
    prevDictionary: '辞書${index - 1}',
    nextDictionary: '辞書${index + 1}',
  );

  Widget build({
    Rect card = const Rect.fromLTWH(200, 100, 320, 400),
    bool visible = true,
    Rect? selection,
    ThemeData? theme,
    Size screen = const Size(800, 600),
  }) => MaterialApp(
    theme: theme,
    home: Scaffold(
      body: Stack(
        children: <Widget>[
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => barrierTaps++,
            ),
          ),
          parkedPopupLayer(
            pos: card,
            visible: visible,
            screen: screen,
            selectionRect: selection,
            child: _FakePage(source: source, onMount: () => mounts++),
          ),
        ],
      ),
    ),
  );
}

Finder _key(String name) => find.byKey(ValueKey<String>('popup-jump-$name'));

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  testWidgets('竖条：画在卡片右侧外，各键发各自的命令，不关弹窗', (WidgetTester tester) async {
    final _Harness h = _Harness();
    await tester.pumpWidget(h.build());
    await tester.pumpAndSettle();
    final Rect bar = tester.getRect(_key('bar'));
    expect(bar.left, 528);
    expect(bar.width, 44);
    expect(h.js.single, contains("'outside'"));
    for (final String wire in <String>[
      'dictprev',
      'dictnext',
      'prev',
      'next',
    ]) {
      h.js.clear();
      await tester.tap(_key(wire));
      await tester.pump();
      expect(h.jumps.single, contains("fushiPopupJump('$wire')"));
    }
    // 留白也算条的一部分。
    await tester.tapAt(bar.topCenter + const Offset(0, 1));
    expect(h.barrierTaps, 0);
    // 条上方的透明处仍归关窗遮罩。
    await tester.tapAt(bar.topCenter - const Offset(0, 6));
    expect(h.barrierTaps, 1);
  });

  testWidgets('只有一个词条时没有词条段；隐藏的组不画', (WidgetTester tester) async {
    final _Harness h = _Harness(state: _Harness.states(entries: 1));
    await tester.pumpWidget(h.build());
    await tester.pumpAndSettle();
    expect(_key('dictionaries'), findsOneWidget);
    expect(_key('entries'), findsNothing);

    final _Harness hidden = _Harness(
      groups: <PopupNavGroup>{PopupNavGroup.entry},
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(hidden.build());
    await tester.pumpAndSettle();
    expect(_key('dictionaries'), findsNothing);
    expect(_key('entries'), findsOneWidget);
    // 到顶 / 到底也关着：词条列表照样能开，只是没有那两颗，也不能切到词典。
    await tester.tap(_key('entries'));
    await tester.pumpAndSettle();
    expect(_key('entry-1'), findsOneWidget);
    expect(_key('panel-top'), findsNothing);
    expect(_key('list-dictionaries'), findsNothing);
  });

  testWidgets('跳转条来去、换侧都不重建弹窗内容', (WidgetTester tester) async {
    final _Harness h = _Harness();
    await tester.pumpWidget(h.build());
    await tester.pumpAndSettle();
    h.source.update(state: PopupJumpState.hidden);
    await tester.pumpAndSettle();
    expect(_key('bar'), findsNothing);
    h.source.update(state: _Harness.states());
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      h.build(card: const Rect.fromLTWH(470, 100, 320, 400)),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(_key('bar')).right, 462);
    await tester.pumpWidget(h.build(visible: false));
    await tester.pumpAndSettle();
    expect(_key('bar'), findsNothing, reason: '停在屏外的层不画');
    // 上面又盖了一层。
    await tester.pumpWidget(h.build());
    h.source.update(active: false);
    await tester.pumpAndSettle();
    expect(_key('bar'), findsNothing);
    expect(h.mounts, 1);
    expect(h.js, hasLength(1), reason: '一直在外面，只告诉网页一次');
  });

  testWidgets('大小：按比例画；调大到放不下时缩到放得下，不退回正文里', (WidgetTester tester) async {
    for (final PopupNavDisplay display in <PopupNavDisplay>[
      PopupNavDisplay.bar,
      PopupNavDisplay.tabs,
    ]) {
      for (final double size in <double>[0.7, 1, 1.5]) {
        final _Harness h = _Harness(display: display, size: size);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(h.build());
        await tester.pumpAndSettle();
        final double base = display == PopupNavDisplay.bar ? 44 : 84;
        expect(tester.getRect(_key('bar')).width, closeTo(base * size, 0.01));
        expect(tester.takeException(), isNull);
      }
    }
    final _Harness h = _Harness(size: 2);
    await tester.pumpWidget(const SizedBox());
    // 右侧只剩 60：200% 的 88 放不下，100% 的 44 放得下。
    await tester.pumpWidget(h.build(card: const Rect.fromLTWH(8, 8, 724, 584)));
    await tester.pumpAndSettle();
    final Rect bar = tester.getRect(_key('bar'));
    expect(bar.left, 740);
    expect(bar.right, lessThanOrEqualTo(800));
    expect(h.js.last, contains("'outside'"));
  });

  testWidgets('四面没空间：弹窗让出一条，跳转条仍在外面；矮得让不出才画进正文', (WidgetTester tester) async {
    final _Harness h = _Harness();
    await tester.pumpWidget(h.build());
    await tester.pumpAndSettle();
    const Rect full = Rect.fromLTWH(4, 4, 792, 592);
    await tester.pumpWidget(h.build(card: full));
    await tester.pumpAndSettle();
    final Rect card = tester.getRect(find.byType(_FakePage));
    final Rect bar = tester.getRect(_key('bar'));
    expect(bar.overlaps(card), isFalse);
    expect(card.height, 592 - (bar.height + 8 + 2 - 4));
    expect(h.js.last, contains("'outside'"));
    // 结果没报上来时卡片也是这么高：来去都不跳。
    h.source.update(state: PopupJumpState.hidden);
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(_FakePage)), card);
    h.source.update(state: _Harness.states());
    await tester.pumpAndSettle();
    expect(h.mounts, 1);

    await tester.pumpWidget(
      h.build(
        card: const Rect.fromLTWH(4, 4, 792, 190),
        screen: const Size(800, 198),
      ),
    );
    await tester.pumpAndSettle();
    expect(_key('bar'), findsNothing);
    expect(h.js.last, contains("'inline'"));
  });

  testWidgets('按住连续走，松手停、不多走一步', (WidgetTester tester) async {
    final _Harness h = _Harness();
    await tester.pumpWidget(h.build());
    await tester.pumpAndSettle();
    final TestGesture press = await tester.startGesture(
      tester.getCenter(_key('dictnext')),
    );
    // 竖条还能拖，按下要先过手势判定的 100ms 才算数。
    await tester.pump(const Duration(milliseconds: 110));
    await tester.pump(const Duration(milliseconds: 420));
    await tester.pump(const Duration(milliseconds: 170));
    await tester.pump(const Duration(milliseconds: 170));
    final int walked = h.jumps.length;
    expect(walked, greaterThanOrEqualTo(3));
    expect(_key('name'), findsOneWidget);
    await press.up();
    await tester.pump(const Duration(seconds: 1));
    expect(h.jumps, hasLength(walked));
    expect(_key('name'), findsNothing);
  });

  testWidgets('滚轮只预选，停下才跳一次', (WidgetTester tester) async {
    final _Harness h = _Harness();
    await tester.pumpWidget(h.build());
    await tester.pumpAndSettle();
    final Offset at = tester.getCenter(_key('dictionaries'));
    for (int i = 0; i < 3; i++) {
      tester.binding.handlePointerEvent(
        PointerScrollEvent(position: at, scrollDelta: const Offset(0, 100)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('5/8'), findsOneWidget);
    expect(h.jumps, isEmpty);
    await tester.pump(const Duration(milliseconds: 260));
    expect(h.jumps.single, contains('fushiPopupJumpToDictionary(4)'));
    h.source.update(state: _Harness.states(index: 4));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('5/8'), findsOneWidget);
  });

  testWidgets('拖动改上下位置，松手存，不算点击', (WidgetTester tester) async {
    final _Harness h = _Harness(
      groups: <PopupNavGroup>{PopupNavGroup.dictionary},
    );
    await tester.pumpWidget(h.build());
    await tester.pumpAndSettle();
    final double top = tester.getRect(_key('bar')).top;
    await tester.drag(_key('dictnext'), const Offset(0, 90));
    await tester.pumpAndSettle();
    expect(tester.getRect(_key('bar')).top, greaterThan(top + 50));
    expect(h.saved.single, greaterThan(50));
    expect(h.jumps, isEmpty);
    expect(h.barrierTaps, 0);
  });

  testWidgets('几十本词典：打开时当前那本在视野里，筛选后点选直达', (WidgetTester tester) async {
    final _Harness h = _Harness(
      state: _Harness.states(dictionaries: 60, index: 50),
    );
    await tester.pumpWidget(h.build());
    await tester.pumpAndSettle();
    await tester.tap(_key('dictionaries'));
    await tester.pumpAndSettle();
    expect(_key('dictionary-50').hitTestable(), findsOneWidget);
    expect(_key('panel-top'), findsOneWidget);
    await tester.enterText(find.byType(EditableText), '辞書7');
    await tester.pumpAndSettle();
    expect(_key('dictionary-7'), findsOneWidget);
    expect(_key('dictionary-50'), findsNothing);
    await tester.tap(_key('dictionary-7'));
    await tester.pumpAndSettle();
    expect(h.jumps.single, contains('fushiPopupJumpToDictionary(7)'));
    expect(_key('panel'), findsNothing);
    expect(h.barrierTaps, 0);
  });

  testWidgets('词条列表：列出每个词条，点了直达；能切到词典', (WidgetTester tester) async {
    for (final ThemeData theme in <ThemeData>[
      ThemeData(platform: TargetPlatform.android),
      ThemeData(platform: TargetPlatform.iOS),
    ]) {
      final _Harness h = _Harness();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(h.build(theme: theme));
      await tester.pumpAndSettle();
      await tester.tap(_key('entries'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      for (int i = 0; i < 5; i++) {
        expect(_key('entry-$i'), findsOneWidget);
      }
      for (final String text in <String>['語3', 'ご3', '意味3']) {
        expect(find.text(text), findsOneWidget);
      }
      expect(find.text('3 dict.'), findsNWidgets(5));
      expect(find.byType(EditableText), findsNothing, reason: '不多就不用筛');
      await tester.tap(_key('list-dictionaries'));
      await tester.pumpAndSettle();
      expect(_key('dictionary-1'), findsOneWidget);
      await tester.tap(_key('list-entries'));
      await tester.pumpAndSettle();
      await tester.tap(_key('entry-3'));
      await tester.pumpAndSettle();
      expect(h.jumps.last, contains('fushiPopupJumpToEntry(3)'));
      expect(_key('panel'), findsNothing);
      expect(h.barrierTaps, 0);
    }
  });

  testWidgets('词条多了能筛：词、读音、释义都算', (WidgetTester tester) async {
    final _Harness h = _Harness(state: _Harness.states(entries: 30));
    await tester.pumpWidget(h.build());
    await tester.pumpAndSettle();
    await tester.tap(_key('entries'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), '意味17');
    await tester.pumpAndSettle();
    expect(_key('entry-17'), findsOneWidget);
    expect(_key('entry-1'), findsNothing);
  });

  testWidgets('触屏：列表贴着跳转条开、不挡住它，行高 48', (WidgetTester tester) async {
    final _Harness h = _Harness(touch: true);
    await tester.pumpWidget(h.build());
    await tester.pumpAndSettle();
    await tester.tap(_key('dictionaries'));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(_key('panel')).overlaps(tester.getRect(_key('bar'))),
      isFalse,
    );
    expect(tester.getSize(_key('dictionary-1')).height, 48);
    // 点外面只关列表。
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(_key('panel'), findsNothing);
    expect(h.barrierTaps, 0);
  });

  testWidgets('书签：点哪本去哪本，当前那本自动进视野，「⋯」到顶到底', (WidgetTester tester) async {
    final _Harness h = _Harness(
      display: PopupNavDisplay.tabs,
      state: _Harness.states(dictionaries: 40, index: 30),
    );
    await tester.pumpWidget(h.build());
    await tester.pumpAndSettle();
    expect(tester.getRect(_key('bar')).height, 400);
    expect(_key('tab-30').hitTestable(), findsOneWidget);
    await tester.tap(_key('tab-29'));
    await tester.pump();
    expect(h.jumps.single, contains('fushiPopupJumpToDictionary(29)'));
    h.source.update(state: _Harness.states(dictionaries: 40, index: 0));
    await tester.pumpAndSettle();
    expect(_key('tab-0').hitTestable(), findsOneWidget);
    await tester.tap(_key('more'));
    await tester.pumpAndSettle();
    await tester.tap(_key('panel-bottom'));
    await tester.pumpAndSettle();
    expect(h.jumps.last, contains("fushiPopupJump('bottom')"));
    expect(h.barrierTaps, 0);

    h.source.update(state: _Harness.states(entries: 1));
    await tester.pumpAndSettle();
    expect(_key('entries'), findsNothing);
  });

  testWidgets('手机整宽卡：横排在卡片下沿外，不盖选词', (WidgetTester tester) async {
    for (final PopupNavDisplay display in <PopupNavDisplay>[
      PopupNavDisplay.bar,
      PopupNavDisplay.tabs,
    ]) {
      final _Harness h = _Harness(display: display, touch: true);
      const Rect word = Rect.fromLTWH(300, 160, 40, 24);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        h.build(card: const Rect.fromLTWH(4, 200, 792, 300), selection: word),
      );
      await tester.pumpAndSettle();
      final Rect bar = tester.getRect(_key('bar'));
      expect(bar.top, 508);
      expect(bar.width, greaterThan(bar.height));
      expect(tester.takeException(), isNull);
    }
  });
}
