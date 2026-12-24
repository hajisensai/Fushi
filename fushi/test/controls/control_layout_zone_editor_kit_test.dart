import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/controls/control_layout_zone_editor_kit.dart';
import 'package:fushi/src/media/manga/reader/manga_control_layout.dart';
import 'package:fushi/src/media/manga/reader/manga_control_layout_editor.dart';
import 'package:fushi/src/reader/reader_control_layout.dart';
import 'package:fushi/src/reader/reader_control_layout_editor.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart'
    show FushiRoleColors;
import 'package:material_ui/material_ui.dart';

/// 三套按钮布局编辑器共用的胶囊：必需按钮（返回 / 设置）有强调描边，其余没有；
/// 文字用与 chip 底色配对的前景。
void main() {
  Future<void> expectChipFaces(
    WidgetTester tester, {
    required Widget editor,
    required String chipKeyPrefix,
    required Map<String, bool> requiredByStorageValue,
  }) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: editor)),
      ),
    );
    await tester.pumpAndSettle();

    int requiredChips = 0;
    int optionalChips = 0;
    for (final MapEntry<String, bool> e in requiredByStorageValue.entries) {
      final Finder face = find.descendant(
        of: find.byKey(ValueKey<String>('$chipKeyPrefix${e.key}')),
        matching: find.byType(ControlLayoutChipFace),
      );
      if (face.evaluate().isEmpty) continue;
      e.value ? requiredChips++ : optionalChips++;
      final FushiRoleColors roles = FushiRoleColors.of(tester.element(face));
      final Container pill = tester.widget<Container>(
        find.descendant(
          of: face,
          matching: find.byWidgetPredicate(
            (Widget w) => w is Container && w.constraints?.minHeight == 36,
          ),
        ),
      );
      final ShapeDecoration decoration = pill.decoration! as ShapeDecoration;
      expect(decoration.color, roles.chipSurface, reason: e.key);
      expect(
        (decoration.shape as StadiumBorder).side,
        e.value
            ? BorderSide(color: roles.accent.withValues(alpha: 0.6))
            : BorderSide.none,
        reason: e.key,
      );
      expect(
        tester
            .widget<Text>(
              find.descendant(of: face, matching: find.byType(Text)),
            )
            .style
            ?.color,
        roles.onChipSurface,
        reason: e.key,
      );
    }
    expect(requiredChips, greaterThan(0));
    expect(optionalChips, greaterThan(0));
  }

  testWidgets('阅读器编辑器：只有必需按钮的胶囊画强调描边', (WidgetTester tester) async {
    await expectChipFaces(
      tester,
      editor: ReaderControlLayoutEditor(
        layout: ReaderControlLayout.defaults,
        onLayoutChanged: (ReaderControlLayout _) async {},
        isTouchControls: false,
      ),
      chipKeyPrefix: 'reader-control-chip-',
      requiredByStorageValue: <String, bool>{
        for (final ReaderControlItem i in ReaderControlItem.values)
          i.storageValue: i.pinnedRequired,
      },
    );
  });

  testWidgets('漫画编辑器：只有必需按钮的胶囊画强调描边', (WidgetTester tester) async {
    await expectChipFaces(
      tester,
      editor: MangaControlLayoutEditor(
        layout: MangaControlLayout.defaults,
        onLayoutChanged: (MangaControlLayout _) async {},
        isTouchControls: false,
      ),
      chipKeyPrefix: 'manga-control-chip-',
      requiredByStorageValue: <String, bool>{
        for (final MangaControlItem i in MangaControlItem.values)
          i.storageValue: i.pinnedRequired,
      },
    );
  });
}
