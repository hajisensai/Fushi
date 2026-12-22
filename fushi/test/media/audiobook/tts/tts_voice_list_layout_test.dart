import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/tts_two_pane_layout.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_list_layout.dart';
import 'package:fushi/src/settings/settings_kit_core.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:material_ui/material_ui.dart';

/// 「朗读声音」版面：宽屏双栏（声音侧栏 + 右侧详情）、窄屏列表 → 推详情；
/// 行首单选一键设为使用中、行尾删除（先确认）；全程可用 Tab + Enter 操作。
void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  const List<TtsVoiceListEntry> voices = <TtsVoiceListEntry>[
    TtsVoiceListEntry(
      id: 'a',
      title: 'Voice A',
      subtitle: 'Online service · Microsoft Edge',
      icon: Icons.cloud,
    ),
    TtsVoiceListEntry(
      id: 'b',
      title: 'Voice B',
      subtitle: 'External service · GPT-SoVITS',
      icon: Icons.devices,
      incomplete: true,
    ),
  ];

  /// 调用记录：`select:x` / `open:x` / `use:x` / `delete:x` / `add:wide|narrow`。
  Future<List<String>> pumpLayout(
    WidgetTester tester,
    Size size, {
    String? activeId = 'a',
    List<TtsVoiceListEntry> initial = voices,
    List<String> suggested = const <String>[],
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final List<String> calls = <String>[];
    List<TtsVoiceListEntry> list = initial;
    String? active = activeId;
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) =>
                TtsVoiceListLayout(
                  voices: list,
                  activeId: active,
                  selectedId: selected,
                  onSelect: (String id) {
                    calls.add('select:$id');
                    setState(() => selected = id);
                  },
                  onOpen: (String id) => calls.add('open:$id'),
                  onUse: (String id) {
                    calls.add('use:$id');
                    setState(() => active = id);
                  },
                  onDelete: (Set<String> ids) async {
                    final bool confirmed = await confirmTtsVoicesDelete(
                      context,
                      names: <String>[
                        for (final TtsVoiceListEntry v in list)
                          if (ids.contains(v.id)) v.title,
                      ],
                      message: 'what happens to ${ids.join('+')}',
                    );
                    if (!confirmed) return false;
                    calls.add('delete:${ids.join('+')}');
                    setState(() {
                      list = <TtsVoiceListEntry>[
                        for (final TtsVoiceListEntry v in list)
                          if (!ids.contains(v.id)) v,
                      ];
                      if (ids.contains(active)) {
                        active = list.isEmpty ? null : list.first.id;
                      }
                    });
                    return true;
                  },
                  onMoveToGroup: (Set<String> ids) async {
                    calls.add('move:${ids.join('+')}');
                    return true;
                  },
                  suggestedGroups: suggested,
                  onGroupByName: () => calls.add('by-name'),
                  onAdd: (bool wide) =>
                      calls.add('add:${wide ? 'wide' : 'narrow'}'),
                  detailBuilder: (BuildContext context, String id) =>
                      ListView(children: <Widget>[Text('detail $id')]),
                  cacheSubtitle: 'Synthesized audio: 3 MB',
                  onClearCache: () => calls.add('clear'),
                ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return calls;
  }

  /// 主焦点是否落在 [finder] 那个 widget 之内（含它自己）。
  bool focusWithin(WidgetTester tester, Finder finder) {
    final BuildContext? focused = FocusManager.instance.primaryFocus?.context;
    if (focused == null) return false;
    final Element target = tester.element(finder);
    if (focused == target) return true;
    bool found = false;
    (focused as Element).visitAncestorElements((Element e) {
      if (e == target) found = true;
      return !found;
    });
    return found;
  }

  /// 连按 Tab 直到焦点进入 [finder]（防死循环：最多 30 次）。
  Future<void> tabTo(WidgetTester tester, Finder finder) async {
    for (int i = 0; i < 30; i++) {
      if (focusWithin(tester, finder)) return;
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    fail('Tab never reached $finder');
  }

  Finder key(String value) => find.byKey(ValueKey<String>(value));

  test('selection falls back to the active voice, then the first one', () {
    expect(
      resolveTtsVoiceSelection(voices, selectedId: 'b', activeId: 'a'),
      'b',
    );
    expect(
      resolveTtsVoiceSelection(voices, selectedId: 'gone', activeId: 'b'),
      'b',
    );
    expect(
      resolveTtsVoiceSelection(voices, selectedId: null, activeId: null),
      'a',
    );
    expect(
      resolveTtsVoiceSelection(
        const <TtsVoiceListEntry>[],
        selectedId: 'a',
        activeId: 'a',
      ),
      isNull,
    );
  });

  testWidgets('1280x800: voice sidebar + detail pane, select shows detail', (
    WidgetTester tester,
  ) async {
    final List<String> calls = await pumpLayout(tester, const Size(1280, 800));
    expect(key('tts-voice-layout-wide'), findsOne);
    expect(key('tts-voice-settings'), findsNothing);

    final Finder sidebar = key('tts-voice-sidebar');
    expect(tester.getSize(sidebar).width, kTtsSidebarWidth);
    for (final String id in <String>['a', 'b']) {
      expect(
        find.descendant(of: sidebar, matching: key('tts-voice-$id')),
        findsOne,
      );
    }
    expect(
      find.descendant(of: sidebar, matching: key('tts-voice-add')),
      findsOne,
    );
    expect(
      find.descendant(of: sidebar, matching: key('tts-voice-cache-clear')),
      findsOne,
    );
    // 没选过：右侧显示使用中的声音，且在侧栏右边。
    expect(find.text('detail a'), findsOne);
    expect(
      tester.getTopLeft(find.text('detail a')).dx,
      greaterThanOrEqualTo(tester.getTopRight(sidebar).dx),
    );
    // 未完成的声音在说明行带警示。
    expect(
      find.textContaining(t.audiobook_tts_voice_incomplete_status),
      findsOne,
    );

    // 焦点导航：Tab 到 B 行、Enter = 在右侧显示（不推页、不改使用中）。
    await tabTo(tester, key('tts-voice-b'));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(calls, <String>['select:b']);
    expect(find.text('detail b'), findsOne);
    expect(find.text('detail a'), findsNothing);

    // 添加声音：双栏下回调带 wide = true（页面据此不推页）。
    await tester.tap(key('tts-voice-add'));
    await tester.pumpAndSettle();
    expect(calls.last, 'add:wide');
  });

  testWidgets('400x800: plain list, tapping a row opens the editor page', (
    WidgetTester tester,
  ) async {
    final List<String> calls = await pumpLayout(tester, const Size(400, 800));
    expect(key('tts-voice-settings'), findsOne);
    expect(key('tts-voice-layout-wide'), findsNothing);
    expect(key('tts-voice-sidebar'), findsNothing);
    expect(find.textContaining('detail'), findsNothing);

    await tester.tap(find.text('Voice B'));
    await tester.pumpAndSettle();
    expect(calls, <String>['open:b']);

    await tester.tap(key('tts-voice-add'));
    await tester.pumpAndSettle();
    expect(calls.last, 'add:narrow');
  });

  for (final Size size in const <Size>[Size(1280, 800), Size(400, 800)]) {
    testWidgets('${size.width.toInt()}w: radio sets the voice in use '
        'via Tab + Enter', (WidgetTester tester) async {
      final List<String> calls = await pumpLayout(tester, size);
      final Finder radioB = key('tts-voice-use-b');
      await tabTo(tester, radioB);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(calls, <String>['use:b']);
      expect(
        tester.widget<FushiRadio<String>>(radioB).groupValue,
        'b',
        reason: 'B is now the voice in use',
      );
      // 已在使用中的再点一次不重复回调。
      await tester.tap(radioB);
      await tester.pumpAndSettle();
      expect(calls, <String>['use:b']);
    });

    testWidgets('${size.width.toInt()}w: delete asks first, cancel keeps it, '
        'confirm deletes', (WidgetTester tester) async {
      final List<String> calls = await pumpLayout(tester, size);
      final Finder deleteA = key('tts-voice-delete-a');

      // 取消：Esc 关掉确认框，什么都不删。
      await tabTo(tester, deleteA);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text(t.audiobook_tts_voice_delete), findsWidgets);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      expect(key('tts-voice-a'), findsOne);

      // 确认：确认键默认聚焦，Enter 即删；删的是使用中的声音时由宿主切换。
      await tester.tap(deleteA);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(calls, <String>['delete:a']);
      expect(key('tts-voice-a'), findsNothing);
      expect(
        tester.widget<FushiRadio<String>>(key('tts-voice-use-b')).groupValue,
        'b',
      );
    });
  }

  TtsVoiceListEntry plain(int i) => TtsVoiceListEntry(
    id: 'p$i',
    title: 'Voice $i',
    subtitle: 'Online service · Microsoft Edge',
    icon: Icons.cloud,
  );

  final List<TtsVoiceListEntry> many = <TtsVoiceListEntry>[
    for (int i = 0; i < 20; i++)
      TtsVoiceListEntry(
        id: 'n$i',
        title: 'Narrator $i',
        subtitle: 'Online service · Microsoft Edge',
        icon: Icons.cloud,
      ),
    const TtsVoiceListEntry(
      id: 'hori',
      title: 'Hori (Horimiya)',
      subtitle: 'External service · Irodori-TTS',
      icon: Icons.devices,
      searchTerms: <String>['Irodori-TTS'],
    ),
  ];

  for (final Size size in const <Size>[Size(1280, 800), Size(420, 900)]) {
    testWidgets('$size: a long voice list can be searched', (
      WidgetTester tester,
    ) async {
      final List<String> calls = await pumpLayout(
        tester,
        size,
        activeId: 'n0',
        initial: many,
      );
      final Finder field = find.descendant(
        of: key('tts-voice-search'),
        matching: find.byType(EditableText),
      );
      await tester.enterText(field, 'irodori');
      await tester.pumpAndSettle();
      expect(key('tts-voice-hori'), findsOne);
      expect(key('tts-voice-n0'), findsNothing);
      expect(key('tts-voice-add'), findsOne);
      await tester.tap(find.text('Hori (Horimiya)'));
      expect(calls, <String>[size.width > 1000 ? 'select:hori' : 'open:hori']);

      await tester.enterText(field, 'zzz');
      await tester.pumpAndSettle();
      expect(key('tts-voice-search-empty'), findsOne);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a short voice list has no search field', (
    WidgetTester tester,
  ) async {
    await pumpLayout(tester, const Size(1280, 800));
    expect(key('tts-voice-search'), findsNothing);
  });

  final List<TtsVoiceListEntry> grouped = <TtsVoiceListEntry>[
    for (int i = 0; i < 6; i++)
      TtsVoiceListEntry(
        id: 'n$i',
        title: 'Narrator $i',
        subtitle: 'Microsoft Edge',
        icon: Icons.cloud,
      ),
    for (final String name in const <String>['Hori', 'Miyamura', 'Remi'])
      TtsVoiceListEntry(
        id: name,
        title: name,
        subtitle: 'Irodori-TTS',
        icon: Icons.devices,
        group: 'Horimiya',
      ),
  ];

  for (final Size size in const <Size>[Size(1280, 800), Size(420, 900)]) {
    testWidgets('$size: groups fold; the one in use starts open', (
      WidgetTester tester,
    ) async {
      await pumpLayout(tester, size, activeId: 'Hori', initial: grouped);
      expect(key('tts-voice-group-Horimiya'), findsOne);
      expect(key('tts-voice-Hori'), findsOne);
      expect(key('tts-voice-n0'), findsNothing);

      await tester.tap(key('tts-voice-group-'));
      await tester.pumpAndSettle();
      expect(key('tts-voice-n0'), findsOne);
      await tester.tap(key('tts-voice-group-Horimiya'));
      await tester.pumpAndSettle();
      expect(key('tts-voice-Hori'), findsNothing);

      // 搜索不受折叠影响，按组名也能搜到。
      await tester.enterText(
        find.descendant(
          of: key('tts-voice-search'),
          matching: find.byType(EditableText),
        ),
        'horimiya',
      );
      await tester.pumpAndSettle();
      expect(key('tts-voice-Remi'), findsOne);
      expect(key('tts-voice-group-Horimiya'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$size: pick a whole group, then move or delete it', (
      WidgetTester tester,
    ) async {
      final List<String> calls = await pumpLayout(
        tester,
        size,
        activeId: 'n0',
        initial: grouped,
      );
      await tester.tap(key('tts-voice-select'));
      await tester.pumpAndSettle();
      await tester.tap(key('tts-voice-check-group-Horimiya'));
      await tester.pumpAndSettle();
      expect(find.text('3 selected'), findsOne);
      await tester.tap(key('tts-voice-move-selected'));
      await tester.pumpAndSettle();
      expect(calls, <String>['move:Hori+Miyamura+Remi']);
      expect(key('tts-voice-selection-bar'), findsNothing);

      await tester.tap(key('tts-voice-select'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Narrator 1'));
      await tester.tap(find.text('Narrator 2'));
      await tester.pumpAndSettle();
      await tester.tap(key('tts-voice-delete-selected'));
      await tester.pumpAndSettle();
      expect(find.text('Delete 2 voices?'), findsOne);
      expect(find.text('what happens to n1+n2'), findsOne);
      // 取消：留在多选里，勾选不丢。
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('2 selected'), findsOne);
      await tester.tap(key('tts-voice-delete-selected'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.audiobook_tts_voice_delete_selected).last);
      await tester.pumpAndSettle();
      expect(calls.last, 'delete:n1+n2');
      expect(key('tts-voice-n1'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('narrow: the actions stay in view while the list scrolls', (
    WidgetTester tester,
  ) async {
    await pumpLayout(
      tester,
      const Size(420, 600),
      initial: <TtsVoiceListEntry>[for (int i = 0; i < 30; i++) plain(i)],
    );
    await tester.tap(key('tts-voice-select'));
    await tester.pumpAndSettle();
    await tester.drag(key('tts-voice-settings'), const Offset(0, -900));
    await tester.pumpAndSettle();
    final double offset = Scrollable.of(
      tester.element(key('tts-voice-p20')),
    ).position.pixels;
    expect(offset, greaterThan(0));
    await tester.tap(find.text('Voice 20'));
    await tester.pumpAndSettle();
    expect(key('tts-voice-delete-selected').hitTestable(), findsOne);
    expect(
      Scrollable.of(tester.element(key('tts-voice-p20'))).position.pixels,
      offset,
    );
  });

  // 页壳的跳转条只认已挂载的分段：「缓存」段若懒加载，跳转条就会在滚动途中
  // 出现 / 消失，把正文推来推去。
  testWidgets('the jump bar does not come and go while scrolling', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(480, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late ScrollController scroll;
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsKitScaffold(
          title: 'Voices',
          bodyConsumesTopPadding: true,
          bodyBuilder:
              (
                BuildContext context,
                ScrollController controller,
                SettingsSectionSpy spy,
              ) {
                scroll = controller;
                return TtsVoiceListLayout(
                  voices: <TtsVoiceListEntry>[
                    for (int i = 0; i < 24; i++) plain(i),
                  ],
                  activeId: 'p0',
                  selectedId: null,
                  scrollController: controller,
                  onSelect: (_) {},
                  onOpen: (_) {},
                  onUse: (_) {},
                  onDelete: (_) async => true,
                  onMoveToGroup: (_) async => true,
                  onAdd: (_) {},
                  detailBuilder: (_, _) => const SizedBox(),
                  onClearCache: null,
                );
              },
        ),
      ),
    );
    await tester.pumpAndSettle();
    final Finder bar = find.byType(SettingsSectionJumpBar);
    expect(bar, findsOne);
    final double extent = scroll.position.maxScrollExtent;
    for (double at = 0; at < extent; at += 100) {
      scroll.jumpTo(at);
      await tester.pumpAndSettle();
      expect(bar, findsOne, reason: 'at $at');
      expect(scroll.position.maxScrollExtent, extent, reason: 'at $at');
    }
  });

  testWidgets('grouping by name is offered only when names suggest it', (
    WidgetTester tester,
  ) async {
    final List<String> calls = await pumpLayout(
      tester,
      const Size(420, 900),
      suggested: <String>['Horimiya'],
    );
    // 入口在第一个声音上面：声音多时不用滚到底才看得到。
    void expectAboveVoices() => expect(
      tester.getTopLeft(key('tts-voice-group-by-name')).dy,
      lessThan(tester.getTopLeft(key('tts-voice-a')).dy),
    );
    expectAboveVoices();
    await tester.tap(key('tts-voice-group-by-name'));
    expect(calls, <String>['by-name']);
    await pumpLayout(
      tester,
      const Size(1280, 800),
      suggested: <String>['Horimiya'],
    );
    expectAboveVoices();
    await pumpLayout(tester, const Size(1280, 800));
    expect(key('tts-voice-group-by-name'), findsNothing);
  });
}
