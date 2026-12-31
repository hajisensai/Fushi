import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/utils/components/fushi_floating_page_chrome.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/glass_unwrap.dart';

void main() {
  Widget buildSubject(Widget child) {
    return MaterialApp(
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
      ),
      home: Scaffold(body: Center(child: child)),
    );
  }

  test('log and editor panels use token typography for monospace text', () {
    final String source = File(
      'lib/src/utils/components/fushi_log_and_editor_panels.dart',
    ).readAsStringSync();
    final DartSource panels = DartSource(source);
    final String logPanel = [
      panels.typeCode('FushiLogPanel'),
      panels.typeCode('_FushiLogPanelState'),
      panels.typeCode('_LogSelectionScrollController'),
      panels.typeCode('_LogSelectionScrollPosition'),
    ].join('\n');
    final String editorPanel = panels.typeCode('FushiEditorPanel');
    expect(logPanel, contains('tokens.type.metadata.copyWith'));
    expect(editorPanel, contains('tokens.type.listSubtitle.copyWith'));
    expect(logPanel, isNot(contains('fontSize: 12')));
    expect(editorPanel, isNot(contains('fontSize: 12')));
  });

  testWidgets('FushiSelectableChip uses MD3 pill, primary fill and checkmark', (
    WidgetTester tester,
  ) async {
    bool selected = true;
    await tester.pumpWidget(
      buildSubject(
        FushiSelectableChip(
          label: 'Theme',
          selected: selected,
          onSelected: (bool value) => selected = value,
        ),
      ),
    );

    final ChoiceChip chip = tester.widget<ChoiceChip>(
      glassUnwrap<ChoiceChip>(find.byType(ChoiceChip)),
    );
    final ColorScheme scheme = Theme.of(
      tester.element(find.byType(ChoiceChip)),
    ).colorScheme;

    expect(chip.selected, isTrue);
    expect(chip.showCheckmark, isTrue);
    expect(chip.shape, isA<StadiumBorder>());
    expect(chip.side, BorderSide.none);
    expect(chip.backgroundColor, scheme.surfaceContainerHigh);
    // 组件重设计 2026-12-30：选中是主题色实底 + 反色字与对勾。
    expect(chip.selectedColor, scheme.primary);
    expect(chip.checkmarkColor, scheme.onPrimary);

    await tester.tap(find.byType(ChoiceChip));
    expect(selected, isFalse);
  });

  testWidgets('FushiSelectableChip registers with the focus root', (
    WidgetTester tester,
  ) async {
    bool selected = false;
    await tester.pumpWidget(
      buildSubject(
        FushiFocusRoot(
          child: FushiSelectableChip(
            focusId: const FushiFocusId('theme-chip'),
            label: 'Theme',
            selected: selected,
            onSelected: (bool value) => selected = value,
          ),
        ),
      ),
    );
    await tester.pump();

    final FushiFocusController root = FushiFocusRoot.controllerOf(
      tester.element(find.byType(ChoiceChip)),
    );
    expect(root.requestById(const FushiFocusId('theme-chip')), isTrue);
    await tester.pump();
    expect(root.activeId, const FushiFocusId('theme-chip'));

    Actions.maybeInvoke<ActivateIntent>(
      root.activeContext!,
      const ActivateIntent(),
    );
    expect(selected, isTrue);
  });

  testWidgets('FushiActionChip uses a tonal pill without outline', (
    WidgetTester tester,
  ) async {
    bool tapped = false;
    await tester.pumpWidget(
      buildSubject(
        FushiActionChip(
          label: 'Open',
          icon: Icons.open_in_new,
          onPressed: () => tapped = true,
        ),
      ),
    );

    final OutlinedButton button = tester.widget<OutlinedButton>(
      glassUnwrap<OutlinedButton>(find.byType(OutlinedButton)),
    );
    expect(button.style!.shape!.resolve(<WidgetState>{}), isA<StadiumBorder>());
    expect(button.style!.side!.resolve(<WidgetState>{}), BorderSide.none);
    expect(find.byIcon(Icons.open_in_new), findsOneWidget);

    await tester.tap(find.byType(FushiActionChip));
    expect(tapped, isTrue);
  });

  testWidgets('FushiListItem resolves standard and compact density heights', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      buildSubject(
        const Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            FushiListItem(title: Text('Standard')),
            FushiListItem(
              title: Text('Compact'),
              density: FushiListDensity.compact,
            ),
          ],
        ),
      ),
    );

    final RenderBox standard = tester.renderObject<RenderBox>(
      find
          .ancestor(
            of: find.text('Standard'),
            matching: find.byType(ConstrainedBox),
          )
          .first,
    );
    final RenderBox compact = tester.renderObject<RenderBox>(
      find
          .ancestor(
            of: find.text('Compact'),
            matching: find.byType(ConstrainedBox),
          )
          .first,
    );

    expect(standard.size.height, 56);
    expect(compact.size.height, 48);
  });

  testWidgets('FushiActionChip registers with the focus root', (
    WidgetTester tester,
  ) async {
    bool tapped = false;
    await tester.pumpWidget(
      buildSubject(
        FushiFocusRoot(
          child: FushiActionChip(
            focusId: const FushiFocusId('open-chip'),
            label: 'Open',
            icon: Icons.open_in_new,
            onPressed: () => tapped = true,
          ),
        ),
      ),
    );
    await tester.pump();

    final FushiFocusController root = FushiFocusRoot.controllerOf(
      tester.element(find.byType(OutlinedButton)),
    );
    expect(root.requestById(const FushiFocusId('open-chip')), isTrue);
    await tester.pump();

    Actions.maybeInvoke<ActivateIntent>(
      root.activeContext!,
      const ActivateIntent(),
    );
    expect(tapped, isTrue);
  });

  testWidgets('FushiTagChip derives readable text color from tag color', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      buildSubject(
        const Wrap(
          children: <Widget>[
            FushiTagChip(label: 'Dark', color: Colors.black),
            FushiTagChip(label: 'Light', color: Colors.white),
          ],
        ),
      ),
    );

    final Text darkText = tester.widget<Text>(find.text('Dark'));
    final Text lightText = tester.widget<Text>(find.text('Light'));
    final AnimatedContainer darkContainer = tester.widget<AnimatedContainer>(
      find
          .ancestor(
            of: find.text('Dark'),
            matching: find.byType(AnimatedContainer),
          )
          .first,
    );

    expect(darkText.style?.color, Colors.white);
    expect(lightText.style?.color, Colors.black);
    expect(
      (darkContainer.decoration! as BoxDecoration).borderRadius,
      BorderRadius.circular(6),
    );
  });

  testWidgets('FushiTagChip surface tone keeps a tag color swatch', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      buildSubject(
        const FushiTagChip(
          label: 'Fiction',
          color: Colors.red,
          selected: true,
          tone: FushiTagChipTone.surface,
        ),
      ),
    );

    final Iterable<AnimatedContainer> containers = tester
        .widgetList<AnimatedContainer>(find.byType(AnimatedContainer));
    final AnimatedContainer chip = containers.firstWhere((
      AnimatedContainer widget,
    ) {
      final Decoration? decoration = widget.decoration;
      return decoration is BoxDecoration && decoration.border != null;
    });
    final DecoratedBox swatch = tester
        .widgetList<DecoratedBox>(find.byType(DecoratedBox))
        .firstWhere((DecoratedBox widget) {
          final Decoration decoration = widget.decoration;
          return decoration is BoxDecoration &&
              decoration.color == Colors.red &&
              decoration.shape == BoxShape.circle;
        });
    final BoxDecoration chipDecoration = chip.decoration! as BoxDecoration;
    final BoxDecoration swatchDecoration = swatch.decoration as BoxDecoration;

    expect(chipDecoration.borderRadius, BorderRadius.circular(6));
    expect(chipDecoration.border, isNotNull);
    expect(swatchDecoration.color, Colors.red);
    expect(swatchDecoration.shape, BoxShape.circle);
  });

  testWidgets('FushiTagChip exposes a compact delete affordance', (
    WidgetTester tester,
  ) async {
    bool deleted = false;
    await tester.pumpWidget(
      buildSubject(
        FushiTagChip(
          label: 'Ctrl+K',
          tone: FushiTagChipTone.surface,
          onDeleted: () => deleted = true,
        ),
      ),
    );

    expect(find.byIcon(FushiIcons.close), findsOneWidget);

    await tester.tap(find.byIcon(FushiIcons.close));
    expect(deleted, isTrue);
  });

  testWidgets('FushiOverflowMenu registers with the focus root and opens', (
    WidgetTester tester,
  ) async {
    int? selected;
    await tester.pumpWidget(
      buildSubject(
        FushiFocusRoot(
          child: Column(
            children: <Widget>[
              FushiOverflowMenu<int>(
                items: <PopupMenuEntry<int>>[
                  FushiPopupMenuItem<int>(label: 'Delete', value: 1),
                ],
                onSelected: (int value) => selected = value,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    final FushiFocusController controller = FushiFocusRoot.controllerOf(
      tester.element(find.byType(FushiOverflowMenu<int>)),
    );
    controller.ensureFocus();
    await tester.pump();

    expect(
      controller.activeId,
      isNotNull,
      reason: 'overflow menus are real command surfaces, not mouse-only dots',
    );
    Actions.maybeInvoke<ActivateIntent>(
      controller.activeContext!,
      const ActivateIntent(),
    );
    await tester.pumpAndSettle();

    expect(find.text('Delete'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(selected, 1);
  });

  testWidgets('FushiPageHeader keeps actions on one row when content fits', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      buildSubject(
        SizedBox(
          width: 360,
          child: FushiPageHeader(
            title: '书架',
            padding: EdgeInsets.zero,
            actions: <Widget>[
              FushiIconButton(
                tooltip: 'Import',
                icon: Icons.library_add_outlined,
                size: 48,
                onTap: () {},
              ),
              FushiIconButton(
                tooltip: 'Collections',
                icon: Icons.collections_bookmark_outlined,
                size: 48,
                onTap: () {},
              ),
              FushiIconButton(
                tooltip: 'Statistics',
                icon: Icons.bar_chart_outlined,
                size: 48,
                onTap: () {},
              ),
            ],
          ),
        ),
      ),
    );

    final double importTop = tester
        .getTopLeft(find.byIcon(Icons.library_add_outlined))
        .dy;
    final double collectionsTop = tester
        .getTopLeft(find.byIcon(Icons.collections_bookmark_outlined))
        .dy;
    final double statisticsTop = tester
        .getTopLeft(find.byIcon(Icons.bar_chart_outlined))
        .dy;

    expect(collectionsTop, importTop);
    expect(statisticsTop, importTop);
  });

  testWidgets(
    'FushiPageHeader custom title aligns segmented navigation with actions',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        buildSubject(
          SizedBox(
            width: 520,
            child: FushiPageHeader.customTitle(
              padding: EdgeInsets.zero,
              title: SegmentedButton<String>(
                showSelectedIcon: false,
                segments: const <ButtonSegment<String>>[
                  ButtonSegment<String>(value: 'library', label: Text('书架')),
                  ButtonSegment<String>(value: 'sources', label: Text('来源')),
                ],
                selected: const <String>{'library'},
                onSelectionChanged: (_) {},
              ),
              actions: <Widget>[
                FushiIconButton(
                  tooltip: 'Import',
                  icon: Icons.library_add_outlined,
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('书架'), findsOneWidget);
      expect(find.text('来源'), findsOneWidget);
      expect(
        tester.getCenter(find.byType(SegmentedButton<String>)).dy,
        tester.getCenter(find.byIcon(Icons.library_add_outlined)).dy,
      );
    },
  );

  // BUG（页头药丸挤标题）：带 label 的动作是否展开成「图标+文字」药丸，必须按
  // **页头本地可用宽**（而非整窗宽）判定。桌面带导航栏 / 分栏时整窗 expanded（≥840）
  // 但页头本地宽只到 medium，旧实现按整窗宽（[MediaQuery.sizeOf]）误展开 4 个药丸，
  // 把 [Expanded] 标题挤到贴按钮甚至折成两行（用户反馈「已经重叠了还没降级成无字」）。
  // 守卫：整窗放宽到 1200(expanded)、页头本地宽压到 720(medium) 时，带 label 动作回落
  // 纯图标（无文字），标题不再被挤。
  testWidgets(
    'FushiPageHeader collapses labeled actions to icons by local width '
    'even when the window is wide',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        buildSubject(
          Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 720, // 页头本地宽 = medium（600–840），整窗 1200 = expanded
              child: FushiPageHeader(
                title: '书架',
                padding: EdgeInsets.zero,
                actions: <Widget>[
                  FushiIconButton(
                    tooltip: 'Import',
                    label: 'Import',
                    icon: Icons.library_add_outlined,
                    onTap: () {},
                  ),
                  FushiIconButton(
                    tooltip: 'Manage',
                    label: 'Manage sources',
                    icon: Icons.folder_copy_outlined,
                    onTap: () {},
                  ),
                  FushiIconButton(
                    tooltip: 'Collections',
                    label: 'Collections',
                    icon: Icons.collections_bookmark_outlined,
                    onTap: () {},
                  ),
                  FushiIconButton(
                    tooltip: 'Statistics',
                    label: 'Statistics',
                    icon: Icons.bar_chart_outlined,
                    onTap: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      // 本地 medium → 回落纯图标（无 label 文字），标题不再被药丸挤压。
      for (final String label in <String>[
        'Import',
        'Manage sources',
        'Collections',
        'Statistics',
      ]) {
        expect(find.text(label), findsNothing, reason: '$label 应折叠为纯图标');
      }
      for (final IconData icon in <IconData>[
        Icons.library_add_outlined,
        Icons.folder_copy_outlined,
        Icons.collections_bookmark_outlined,
        Icons.bar_chart_outlined,
      ]) {
        expect(find.byIcon(icon), findsOneWidget, reason: '$icon 应仍可见');
      }
      expect(find.text('书架'), findsOneWidget);
    },
  );

  // 反向守卫：页头本地宽达到 expanded（≥840）时，带 label 动作展开成图标+文字药丸
  // （宽窗零行为变化）。
  testWidgets(
    'FushiPageHeader expands labeled actions when local width is expanded',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        buildSubject(
          Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 1000, // 页头本地宽 = expanded（≥840）
              child: FushiPageHeader(
                title: '书架',
                padding: EdgeInsets.zero,
                actions: <Widget>[
                  FushiIconButton(
                    tooltip: 'Import',
                    label: 'Import',
                    icon: Icons.library_add_outlined,
                    onTap: () {},
                  ),
                  FushiIconButton(
                    tooltip: 'Statistics',
                    label: 'Statistics',
                    icon: Icons.bar_chart_outlined,
                    onTap: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('Import'), findsOneWidget);
      expect(find.text('Statistics'), findsOneWidget);
    },
  );

  // TODO-955: 内容放得下时，4 个动作 icon 必须贴页头最右侧（回归前被 7ce19740c 的
  // Flexible+反向 ScrollView 平分宽度推到了页头中间）。断言最右动作的右缘 ~= 页头右
  // 内边界，而非停在中部。
  testWidgets('FushiPageHeader right-aligns actions when content fits', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      buildSubject(
        SizedBox(
          width: 600,
          child: FushiPageHeader(
            title: '书架',
            padding: EdgeInsets.zero,
            actions: <Widget>[
              FushiIconButton(
                tooltip: 'Import',
                icon: Icons.library_add_outlined,
                size: 48,
                onTap: () {},
              ),
              FushiIconButton(
                tooltip: 'Collections',
                icon: Icons.collections_bookmark_outlined,
                size: 48,
                onTap: () {},
              ),
              FushiIconButton(
                tooltip: 'Statistics',
                icon: Icons.bar_chart_outlined,
                size: 48,
                onTap: () {},
              ),
            ],
          ),
        ),
      ),
    );

    final double headerRight = tester
        .getTopRight(find.byType(FushiPageHeader))
        .dx;
    // bar_chart 是 _buildActionRow 里最后一个动作，视觉上最靠右。
    final double lastActionRight = tester
        .getTopRight(find.byIcon(Icons.bar_chart_outlined))
        .dx;
    final double headerLeft = tester
        .getTopLeft(find.byType(FushiPageHeader))
        .dx;
    final double headerMid = headerLeft + (headerRight - headerLeft) / 2;

    // 必须贴右（48px 按钮内 icon 居中，icon 右缘距按钮右缘约 12px，留 40px 余量）。
    expect(lastActionRight, greaterThan(headerRight - 40));
    // 且明显不在中部（回归态下最右动作约落在 headerMid+96 处）。
    expect(lastActionRight, greaterThan(headerMid + 120));
  });

  // TODO-955 / TODO-616: 窄窗动作总宽超过可用宽时仍不得抛 RenderFlex overflow（动作区
  // 收缩 + 横向可滚），守住 616 修的溢出场景不被 955 的靠右修复带回归。
  testWidgets(
    'FushiPageHeader scrolls actions without overflow on narrow width',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        buildSubject(
          SizedBox(
            width: 160,
            child: FushiPageHeader(
              title: '一本标题很长很长很长很长很长很长的书',
              padding: EdgeInsets.zero,
              actions: <Widget>[
                FushiIconButton(
                  tooltip: 'Import',
                  icon: Icons.library_add_outlined,
                  size: 48,
                  onTap: () {},
                ),
                FushiIconButton(
                  tooltip: 'Collections',
                  icon: Icons.collections_bookmark_outlined,
                  size: 48,
                  onTap: () {},
                ),
                FushiIconButton(
                  tooltip: 'Statistics',
                  icon: Icons.bar_chart_outlined,
                  size: 48,
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.byType(SingleChildScrollView), findsWidgets);
    },
  );

  // TODO-1126 / BUG-541: 窄窗下动作区按内容自然宽（不再与标题等 flex 五五均分右半
  // 幅）。旧实现动作视口恒占页头右半幅，窄窗时 4 个图标自然宽超右半幅 →
  // reverse:true 把最左侧 Icons.add 裁到视口外（用户看到像个「-」）。守卫：最左
  // add 在 300 / 208 窄宽下可见、水平落在页头视口内、不抛 RenderFlex overflow；
  // 其余动作要么外露、要么在 ⋯ 菜单里，一个不丢。
  Future<void> pumpNarrowHeader(
    WidgetTester tester, {
    required double width,
  }) async {
    await tester.pumpWidget(
      buildSubject(
        SizedBox(
          width: width,
          child: FushiPageHeader(
            title: '视频',
            padding: EdgeInsets.zero,
            actions: <Widget>[
              FushiIconButton(
                tooltip: 'Add',
                icon: Icons.add,
                size: 48,
                onTap: () {},
              ),
              FushiIconButton(
                tooltip: 'Import',
                icon: Icons.folder_copy_outlined,
                size: 48,
                onTap: () {},
              ),
              FushiIconButton(
                tooltip: 'Collections',
                icon: Icons.collections_bookmark_outlined,
                size: 48,
                onTap: () {},
              ),
              FushiIconButton(
                tooltip: 'Statistics',
                icon: Icons.bar_chart_outlined,
                size: 48,
                onTap: () {},
              ),
            ],
          ),
        ),
      ),
    );
  }

  for (final double narrowWidth in <double>[300, 208]) {
    testWidgets(
      'FushiPageHeader keeps leftmost add action visible at ${narrowWidth}px',
      (WidgetTester tester) async {
        await pumpNarrowHeader(tester, width: narrowWidth);

        // 无 RenderFlex overflow（旧实现窄窗会抛 OVERFLOWING）。
        expect(tester.takeException(), isNull);

        final Rect headerRect = tester.getRect(find.byType(FushiPageHeader));

        // 4 个动作一个都不丢：放不下的按优先级（默认 = 列表顺序，越靠后越先收）
        // 收进 ⋯（统一自适应收纳），最左 add 优先级最高、最后才收。
        expect(find.byIcon(Icons.add), findsOneWidget, reason: '最左 add 应外露');
        final List<String> collapsed = <String>[
          for (final (IconData icon, String tooltip) in <(IconData, String)>[
            (Icons.folder_copy_outlined, 'Import'),
            (Icons.collections_bookmark_outlined, 'Collections'),
            (Icons.bar_chart_outlined, 'Statistics'),
          ])
            if (find.byIcon(icon).evaluate().isEmpty) tooltip,
        ];

        // 回归目标：最左侧 Icons.add 必须完整落在页头视口内（旧实现
        // 把它裁到右半幅视口的左缘之外，用户看到像个「-」）。
        // 用 tester.getRect 拿到的是图标的真实绘制位置；不被裁则它落在
        // [headerRect.left, headerRect.right] 区间内。
        final Rect addRect = tester.getRect(find.byIcon(Icons.add));
        expect(
          addRect.left,
          greaterThanOrEqualTo(headerRect.left - 0.5),
          reason: '最左 Icons.add 左缘不得被裁到页头视口左侧之外',
        );
        expect(
          addRect.right,
          lessThanOrEqualTo(headerRect.right + 0.5),
          reason: '最左 Icons.add 必须完整落在页头视口内',
        );

        if (collapsed.isNotEmpty) {
          await tester.tap(find.byKey(kFushiHeaderOverflowMenuKey));
          await tester.pumpAndSettle();
          for (final String tooltip in collapsed) {
            expect(
              find.text(tooltip),
              findsOneWidget,
              reason: '被收的 $tooltip 必须在 ⋯ 菜单里',
            );
          }
        }
      },
    );
  }

  // TODO-667: 手机竖排 / 窄窗（compact 尺寸类，宽 < 600）下页头顶距应收到 `page`
  // (16)，而桌面 / 平板（>= 600）保持 `page + 8`(24)。验证三档行为，并守住手机首页
  // 书架标题不再离顶部多空一行。
  Future<double> measureHeaderTop(
    WidgetTester tester, {
    required double width,
    bool compact = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        ),
        home: MediaQuery(
          data: MediaQueryData(size: Size(width, 800)),
          child: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: FushiPageHeader(title: '书架', compact: compact),
              ),
            ),
          ),
        ),
      ),
    );
    final double headerTop = tester.getTopLeft(find.byType(FushiPageHeader)).dy;
    // M3E 悬浮页头：标题装在悬浮标题胶囊里，顶距量的是胶囊上沿（胶囊就是
    // 页头标题带本身）；Apple / 无胶囊时仍量文字。
    final Finder capsule = find.ancestor(
      of: find.text('书架'),
      matching: find.byType(FushiPageChromeTitle),
    );
    final double titleTop = tester
        .getTopLeft(
          capsule.evaluate().isEmpty ? find.text('书架') : capsule.first,
        )
        .dy;
    return titleTop - headerTop;
  }

  testWidgets(
    'FushiPageHeader trims top gap to page on compact (phone) width',
    (WidgetTester tester) async {
      final double phoneTop = await measureHeaderTop(tester, width: 360);
      // page = 20；不再是 page + 8 = 28。
      expect(phoneTop, moreOrLessEquals(20, epsilon: 0.5));
    },
  );

  testWidgets(
    'FushiPageHeader keeps page + 8 top gap on desktop/tablet width',
    (WidgetTester tester) async {
      final double tabletTop = await measureHeaderTop(tester, width: 700);
      final double desktopTop = await measureHeaderTop(tester, width: 1000);
      // page + 8 = 28，桌面 / 平板不变。
      expect(tabletTop, moreOrLessEquals(28, epsilon: 0.5));
      expect(desktopTop, moreOrLessEquals(28, epsilon: 0.5));
    },
  );

  testWidgets('FushiPageHeader compact mode uses the smallest gap regardless '
      'of window width', (WidgetTester tester) async {
    final double phoneCompact = await measureHeaderTop(
      tester,
      width: 360,
      compact: true,
    );
    final double desktopCompact = await measureHeaderTop(
      tester,
      width: 1000,
      compact: true,
    );
    // gap = 8，compact（上方有 AppBar）顶距最小，且不受窗口尺寸类影响。
    expect(phoneCompact, moreOrLessEquals(8, epsilon: 0.5));
    expect(desktopCompact, moreOrLessEquals(8, epsilon: 0.5));
  });

  testWidgets('FushiBadge uses the shared compact radius', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      buildSubject(const FushiBadge(icon: Icons.headphones_outlined)),
    );

    final Container badge = tester.widget<Container>(find.byType(Container));

    expect(
      (badge.decoration! as BoxDecoration).borderRadius,
      BorderRadius.circular(6),
    );
    expect(find.byIcon(Icons.headphones_outlined), findsOneWidget);
  });

  testWidgets('FushiColorSwatch uses token radius and selected border', (
    WidgetTester tester,
  ) async {
    bool tapped = false;
    await tester.pumpWidget(
      buildSubject(
        FushiColorSwatch(
          color: Colors.green,
          selected: true,
          onTap: () => tapped = true,
        ),
      ),
    );

    final AnimatedContainer swatch = tester
        .widgetList<AnimatedContainer>(find.byType(AnimatedContainer))
        .firstWhere((AnimatedContainer widget) {
          final Decoration decoration = widget.decoration!;
          return decoration is BoxDecoration &&
              decoration.color == Colors.green;
        });
    final BoxDecoration decoration = swatch.decoration as BoxDecoration;

    expect(decoration.color, Colors.green);
    expect(decoration.borderRadius, BorderRadius.circular(6));
    expect(decoration.border, isNotNull);

    await tester.tap(find.byType(FushiColorSwatch));
    expect(tapped, isTrue);
  });

  testWidgets('FushiPreviewSwitch renders a real disabled MD3 switch', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      buildSubject(
        const FushiPreviewSwitch(
          trackColor: Colors.blue,
          thumbColor: Colors.white,
        ),
      ),
    );

    final Switch previewSwitch = tester.widget<Switch>(
      glassUnwrap<Switch>(find.byType(Switch)),
    );
    final Color trackColor = previewSwitch.trackColor!.resolve(<WidgetState>{
      WidgetState.disabled,
      WidgetState.selected,
    })!;
    final Color thumbColor = previewSwitch.thumbColor!.resolve(<WidgetState>{
      WidgetState.disabled,
      WidgetState.selected,
    })!;

    expect(previewSwitch.value, isTrue);
    expect(previewSwitch.onChanged, isNull);
    expect(trackColor, Colors.blue);
    expect(thumbColor, Colors.white);
  });

  testWidgets('FushiTransientScaffold uses the page surface', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: FushiTransientScaffold(body: Text('loading'))),
    );

    final Scaffold scaffold = tester.widget<Scaffold>(find.byType(Scaffold));

    expect(scaffold.backgroundColor, ThemeData().colorScheme.surface);
    expect(find.text('loading'), findsOneWidget);
  });

  testWidgets('FushiOverlayScaffold preserves transparent overlay chrome', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: FushiOverlayScaffold(body: Text('popup'))),
    );

    final Scaffold scaffold = tester.widget<Scaffold>(find.byType(Scaffold));

    expect(scaffold.backgroundColor, Colors.transparent);
    expect(find.text('popup'), findsOneWidget);
  });

  testWidgets('FushiModalSheetFrame owns sheet header and footer chrome', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      buildSubject(
        const FushiModalSheetFrame(
          title: 'Filters',
          leadingIcon: Icons.sell_outlined,
          body: Text('Body'),
          footer: Text('Footer'),
        ),
      ),
    );

    final Icon icon = tester.widget<Icon>(find.byIcon(Icons.sell_outlined));

    expect(find.byType(SafeArea), findsOneWidget);
    expect(find.text('Filters'), findsOneWidget);
    expect(find.text('Body'), findsOneWidget);
    expect(find.text('Footer'), findsOneWidget);
    expect(icon.size, 20);
    // MD3 sheet 底部动作区不压分隔线（2026-10-04 弹层统一）。
    expect(find.byType(Divider), findsNothing);
  });

  testWidgets('FushiModalSheetFrame makes long sheet bodies scrollable', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      buildSubject(
        FushiModalSheetFrame(
          title: 'Long sheet',
          scrollable: true,
          body: Column(
            children: List<Widget>.generate(
              20,
              (int index) => Text('Row $index'),
            ),
          ),
        ),
      ),
    );

    expect(find.byType(Flexible), findsOneWidget);
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    expect(find.text('Long sheet'), findsOneWidget);
  });

  testWidgets('FushiModalSheetFrame can constrain tall sheet height', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      buildSubject(
        const FushiModalSheetFrame(
          maxHeightFactor: 0.5,
          scrollable: true,
          body: SizedBox(height: 1000, child: Text('Tall body')),
        ),
      ),
    );

    final bool hasFrameConstraint = tester
        .widgetList<ConstrainedBox>(find.byType(ConstrainedBox))
        .any((ConstrainedBox box) => box.constraints.maxHeight == 300);
    expect(hasFrameConstraint, isTrue);
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    expect(find.text('Tall body'), findsOneWidget);
  });

  testWidgets('FushiDialogFrame owns MD3 dialog shell chrome', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      buildSubject(const FushiDialogFrame(child: Text('Dialog body'))),
    );

    final Dialog dialog = tester.widget<Dialog>(
      glassUnwrap<Dialog>(find.byType(Dialog)),
    );
    final RoundedRectangleBorder shape =
        dialog.shape! as RoundedRectangleBorder;

    expect(find.text('Dialog body'), findsOneWidget);
    // MD3 Expressive 刷新：对话框容器圆角 = M3 规范 extra-large 28。
    expect(shape.borderRadius, BorderRadius.circular(28));
    expect(dialog.clipBehavior, Clip.antiAlias);
    expect(find.byType(SingleChildScrollView), findsOneWidget);
  });

  testWidgets('FushiPopupSurface can render a borderless popup shell', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      buildSubject(
        const FushiPopupSurface(
          showBorder: false,
          clipBehavior: Clip.none,
          child: Text('Popup'),
        ),
      ),
    );

    final Finder surfaceMaterial = find.descendant(
      of: find.byType(FushiPopupSurface),
      matching: find.byType(Material),
    );
    final Material material = tester.widget<Material>(surfaceMaterial);
    final RoundedRectangleBorder shape =
        material.shape! as RoundedRectangleBorder;

    expect(find.text('Popup'), findsOneWidget);
    expect(material.clipBehavior, Clip.none);
    expect(shape.side, BorderSide.none);
  });

  testWidgets(
    'FushiToolScaffold default back button registers with focus root',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
          ),
          home: const Scaffold(body: Text('home')),
          routes: <String, WidgetBuilder>{
            '/tool': (BuildContext context) => const FushiFocusRoot(
              child: FushiToolScaffold(title: 'Tool', body: Text('tool')),
            ),
          },
        ),
      );
      Navigator.of(tester.element(find.text('home'))).pushNamed('/tool');
      await tester.pumpAndSettle();

      final FushiFocusController controller = FushiFocusRoot.controllerOf(
        tester.element(find.text('Tool')),
      );
      controller.ensureFocus();
      await tester.pump();

      expect(
        controller.activeId,
        isNotNull,
        reason:
            'the default tool-page back button must be reachable by '
            'custom gamepad focus, not only by touch or system back',
      );
      Actions.maybeInvoke<ActivateIntent>(
        controller.activeContext!,
        const ActivateIntent(),
      );
      await tester.pumpAndSettle();

      expect(find.text('home'), findsOneWidget);
    },
  );

  testWidgets('FushiCompactSearchRow icon buttons register with focus root', (
    WidgetTester tester,
  ) async {
    final TextEditingController textController = TextEditingController(
      text: 'term',
    );
    final FocusNode fieldFocus = FocusNode();
    int closes = 0;
    String? submitted;
    addTearDown(textController.dispose);
    addTearDown(fieldFocus.dispose);

    await tester.pumpWidget(
      buildSubject(
        FushiFocusRoot(
          child: FushiCompactSearchRow(
            controller: textController,
            focusNode: fieldFocus,
            hintText: 'Search',
            onClose: () => closes += 1,
            onSubmit: (String value) => submitted = value,
          ),
        ),
      ),
    );
    await tester.pump();

    final FushiFocusController controller = FushiFocusRoot.controllerOf(
      tester.element(find.byType(FushiCompactSearchRow)),
    );
    controller.ensureFocus();
    await tester.pump();

    expect(
      controller.activeId,
      isNotNull,
      reason: 'compact search close/search buttons must not be pointer-only',
    );
    Actions.maybeInvoke<ActivateIntent>(
      controller.activeContext!,
      const ActivateIntent(),
    );
    await tester.pump();
    expect(closes, 1);

    // Row order on mobile is [close] [field] [paste] [search]: the default test
    // platform is android, where the input suffix is now a one-tap paste button
    // sitting between the field and the search button. The (unregistered) field
    // is a D-pad stop too — before the gamepad focus rewrite the engine only saw
    // registered targets, so a controller could never reach the search field.
    expect(controller.move(FushiFocusDirection.right), isTrue);
    await tester.pump();
    expect(
      fieldFocus.hasPrimaryFocus,
      isTrue,
      reason: 'D-pad must be able to land on the search field',
    );
    expect(controller.move(FushiFocusDirection.right), isTrue);
    await tester.pump();
    expect(controller.move(FushiFocusDirection.right), isTrue);
    await tester.pump();
    Actions.maybeInvoke<ActivateIntent>(
      controller.activeContext!,
      const ActivateIntent(),
    );
    await tester.pump();
    expect(submitted, 'term');
  });
}
