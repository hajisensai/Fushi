import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/models/local_audio_source_pref.dart';
import 'package:fushi/src/pages/implementations/local_audio_sources_dialog.dart';
import 'package:fushi/src/utils/components/fushi_horizontal_edge_fade.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart'
    show FushiDragHandle;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/fushi_reorderable_column.dart';
import 'package:fushi/src/utils/misc/local_audio_db.dart';

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  Widget buildApp(Widget home) => TranslationProvider(
    child: MaterialApp(home: Scaffold(body: home)),
  );

  // 把对话框放进指定缩放的 FushiAppUiScale 下（验证 BUG-029 的拖拽门控）。
  Widget buildScaledApp(Widget home, double scale) => TranslationProvider(
    child: MaterialApp(
      home: Scaffold(
        body: FushiAppUiScale(scale: scale, child: home),
      ),
    ),
  );

  group('merge', () {
    test('keeps saved order and drops sources no longer in the db', () {
      final List<LocalAudioSourcePref> merged = LocalAudioSourcesDialog.merge(
        const <LocalAudioSourcePref>[
          LocalAudioSourcePref(name: 'forvo', enabled: false),
          LocalAudioSourcePref(name: 'gone'), // 库里已没有 → 丢弃
          LocalAudioSourcePref(name: 'nhk16'),
        ],
        <String>['nhk16', 'forvo'],
      );
      expect(merged.map((LocalAudioSourcePref s) => s.name), <String>[
        'forvo',
        'nhk16',
      ]);
      // 保留各自 enabled
      expect(merged.firstWhere((s) => s.name == 'forvo').enabled, isFalse);
    });

    test('appends newly discovered sources as enabled, after saved ones', () {
      final List<LocalAudioSourcePref> merged = LocalAudioSourcesDialog.merge(
        const <LocalAudioSourcePref>[LocalAudioSourcePref(name: 'nhk16')],
        <String>['nhk16', 'forvo', 'oald10'],
      );
      expect(merged.map((LocalAudioSourcePref s) => s.name), <String>[
        'nhk16',
        'forvo',
        'oald10',
      ]);
      expect(merged[1].enabled, isTrue);
      expect(merged[2].enabled, isTrue);
    });
  });

  testWidgets('renders one row per merged source after enumeration', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      buildApp(
        LocalAudioSourcesDialog(
          dbPath: '/tmp/x.db',
          savedPrefs: const <LocalAudioSourcePref>[
            LocalAudioSourcePref(name: 'nhk16'),
          ],
          listSources: () async => <String>['nhk16', 'forvo'],
          onApply: (_) async {},
        ),
      ),
    );
    // 枚举是 async：先 loading，settle 后出行。
    await tester.pumpAndSettle();
    expect(find.text('nhk16'), findsOneWidget);
    expect(find.text('forvo'), findsOneWidget);
  });

  testWidgets('BUG-6481: a damaged db says so and keeps the saved order', (
    WidgetTester tester,
  ) async {
    bool applied = false;
    await tester.pumpWidget(
      buildApp(
        LocalAudioSourcesDialog(
          dbPath: '/tmp/torn.db',
          savedPrefs: const <LocalAudioSourcePref>[
            LocalAudioSourcePref(name: 'nhk16', enabled: false),
          ],
          listSources: () async => throw const LocalAudioUnavailableError(
            reason: LocalAudioUnavailableReason.damaged,
          ),
          onApply: (_) async => applied = true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(t.local_audio_db_damaged), findsOneWidget);
    expect(find.text(t.local_audio_no_sources), findsNothing);
    await tester.tap(find.text(t.dialog_close));
    await tester.pumpAndSettle();
    expect(applied, isFalse, reason: '没读到真实来源时不能把已存的偏好清空');
  });

  testWidgets('empty db shows the no-sources message', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      buildApp(
        LocalAudioSourcesDialog(
          dbPath: '/tmp/empty.db',
          savedPrefs: const <LocalAudioSourcePref>[],
          listSources: () async => const <String>[],
          onApply: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(t.local_audio_no_sources), findsOneWidget);
  });

  testWidgets('close applies the current prefs', (WidgetTester tester) async {
    List<LocalAudioSourcePref>? applied;
    await tester.pumpWidget(
      buildApp(
        LocalAudioSourcesDialog(
          dbPath: '/tmp/x.db',
          savedPrefs: const <LocalAudioSourcePref>[],
          listSources: () async => <String>['nhk16'],
          onApply: (List<LocalAudioSourcePref> p) async => applied = p,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.dialog_close));
    await tester.pumpAndSettle();
    expect(applied, isNotNull);
    expect(applied!.single.name, 'nhk16');
  });

  // BUG-029：缩放态下 SDK ReorderableListView 的 Overlay 拖拽代理会飞出屏幕；改用自实现的
  // FushiReorderableColumn（局部坐标拖拽），缩放下精确跟手、零偏移、视觉一致。
  LocalAudioSourcesDialog threeSourceDialog(
    void Function(List<LocalAudioSourcePref>) onApply,
  ) => LocalAudioSourcesDialog(
    dbPath: '/tmp/x.db',
    savedPrefs: const <LocalAudioSourcePref>[],
    listSources: () async => <String>['nhk16', 'forvo', 'oald10'],
    onApply: (List<LocalAudioSourcePref> p) async => onApply(p),
  );

  // iOS 反馈（BUG-3309 同批）：行尾不再是常驻裸 ^ / v 箭头，而是 M3E 拖拽把手；
  // 把手是可聚焦菜单按钮，「上移 / 下移」是键盘 / 手柄 / 读屏的重排路径。
  testWidgets('row trailing is a drag handle whose menu moves the row', (
    WidgetTester tester,
  ) async {
    List<LocalAudioSourcePref>? applied;
    await tester.pumpWidget(
      buildApp(
        threeSourceDialog((List<LocalAudioSourcePref> p) => applied = p),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip(t.move_up), findsNothing);
    expect(find.byTooltip(t.move_down), findsNothing);
    expect(find.byType(FushiDragHandle), findsNWidgets(3));
    expect(
      find.ancestor(
        of: find.byType(SingleChildScrollView),
        matching: find.byType(FushiHorizontalEdgeFade),
      ),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('local_audio_source_handle_nhk16')),
    );
    await tester.pumpAndSettle();
    // 首行：上移不可用、下移可用。
    final PopupMenuItem<int> up = tester.widget(
      find.ancestor(
        of: find.text(t.move_up),
        matching: find.byType(PopupMenuItem<int>),
      ),
    );
    expect(up.enabled, isFalse);
    await tester.tap(find.text(t.move_down));
    await tester.pumpAndSettle();

    await tester.tap(find.text(t.dialog_close));
    await tester.pumpAndSettle();
    expect(applied!.map((LocalAudioSourcePref s) => s.name).toList(), <String>[
      'forvo',
      'nhk16',
      'oald10',
    ]);
  });

  // 审查 PR #2098：把手视觉只有 32px（size 20 + 12），热区必须撑到 M3 最小交互
  // 尺寸 48dp，且视觉尺寸不变；把手视觉框外、48dp 热区内的一点也要能打开菜单。
  testWidgets('drag handle hit target is at least 48dp, visual stays 32', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(buildApp(threeSourceDialog((_) {})));
    await tester.pumpAndSettle();

    final Finder handleButton = find.byKey(
      const ValueKey<String>('local_audio_source_handle_forvo'),
    );
    final Size hit = tester.getSize(handleButton);
    expect(hit.width, greaterThanOrEqualTo(kMinInteractiveDimension));
    expect(hit.height, greaterThanOrEqualTo(kMinInteractiveDimension));

    final Finder visual = find.descendant(
      of: handleButton,
      matching: find.byType(FushiDragHandle),
    );
    expect(tester.getSize(visual), const Size(32, 32));

    // 视觉框半宽 16，热区半宽 24：取中心右侧 22px，落在视觉框外、热区内。
    final Offset edge = tester.getCenter(handleButton) + const Offset(22, 0);
    expect(tester.getRect(visual).contains(edge), isFalse);
    expect(tester.getRect(handleButton).contains(edge), isTrue);
    await tester.tapAt(edge);
    await tester.pumpAndSettle();
    expect(find.text(t.move_down), findsOneWidget);
    expect(find.text(t.move_up), findsOneWidget);
  });

  testWidgets('uses FushiReorderableColumn (not SDK ReorderableListView)', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(buildApp(threeSourceDialog((_) {})));
    await tester.pumpAndSettle();
    expect(find.byType(FushiReorderableColumn), findsOneWidget);
    expect(find.byType(ReorderableListView), findsNothing);
  });

  testWidgets(
    'long-press drag reorders sub-sources under 0.5 UI scale (BUG-029)',
    (WidgetTester tester) async {
      List<LocalAudioSourcePref>? applied;
      await tester.pumpWidget(
        buildScaledApp(
          threeSourceDialog((List<LocalAudioSourcePref> p) {
            applied = p;
          }),
          0.5,
        ),
      );
      await tester.pumpAndSettle();

      final Offset start = tester.getCenter(find.text('nhk16'));
      final Offset next = tester.getCenter(find.text('forvo'));
      final TestGesture gesture = await tester.startGesture(start);
      await tester.pump(const Duration(milliseconds: 600));
      await gesture.moveTo(Offset.lerp(start, next, 0.6)!);
      await tester.pump();
      await gesture.moveTo(next);
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      await tester.tap(find.text(t.dialog_close));
      await tester.pumpAndSettle();

      expect(applied, isNotNull);
      final List<String> order = applied!
          .map((LocalAudioSourcePref s) => s.name)
          .toList();
      // nhk16 被拖到 forvo 之后（缩放下真实生效、未飞走）。
      expect(order.indexOf('nhk16'), greaterThan(order.indexOf('forvo')));
      expect(order.length, 3);
    },
  );

  // BUG-445：行数多到超过对话框受限高度时，列表必须可滚动且不 RenderFlex 溢出
  // （此前 FushiReorderableColumn 自身不滚动、直接塞进 maxHeight 受限的 ConstrainedBox
  // → 出框 + 无法滚动看到下面的行）。修复后外层包了 SingleChildScrollView。
  testWidgets(
    'many sources scroll without overflow inside the constrained dialog '
    '(BUG-445)',
    (WidgetTester tester) async {
      // 给一个矮窗口（高 240），强制内容（24 行）远超 maxHeight 上限（被 clamp 到 128），
      // 复现「行多到超过受限高度」的真实条件。
      tester.view.physicalSize = const Size(800, 240);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final List<String> manySources = List<String>.generate(
        24,
        (int i) => 'source_$i',
      );
      await tester.pumpWidget(
        buildApp(
          LocalAudioSourcesDialog(
            dbPath: '/tmp/many.db',
            savedPrefs: const <LocalAudioSourcePref>[],
            listSources: () async => manySources,
            onApply: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) 内容超高也不抛 RenderFlex 溢出异常。
      expect(tester.takeException(), isNull);

      // 2) 列表确实落在一个可滚动视口里（出框无法滚动的根因就是缺这一层）。
      final Finder scrollable = find.descendant(
        of: find.byType(FushiReorderableColumn),
        matching: find.byType(Scrollable),
      );
      // FushiReorderableColumn 自身不含 Scrollable，故这里命中的是包住它的外层视口。
      final Finder outerScrollable = find.ancestor(
        of: find.byType(FushiReorderableColumn),
        matching: find.byType(Scrollable),
      );
      expect(scrollable, findsNothing); // 组件本体仍不带滚动（向后兼容）
      expect(outerScrollable, findsWidgets); // 但被外层滚动视口包住

      // 3) 实际可滚：滚动后能看到原本被裁掉的尾部行。
      final ScrollableState state = tester.state(outerScrollable.first);
      expect(state.position.maxScrollExtent, greaterThan(0));
      state.position.jumpTo(state.position.maxScrollExtent);
      await tester.pump();
      expect(find.text('source_23'), findsOneWidget);
    },
  );
}
