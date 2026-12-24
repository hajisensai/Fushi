import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';

// 反馈 jIlpJV-xW4（BUG：「文字显示不全」）：带标题的字段，标题曾被填充块上沿切掉、
// 或骑在边框线上露出一半。2026-12-22 起 Fushi 与 Apple 的输入框都走 Cupertino：标题
// 是框外的独立一行，整行落在输入框上方、不与它重叠。桌面与移动两种密度各量一遍。

Future<void> _pump(
  WidgetTester tester, {
  required VisualDensity density,
  required Widget child,
}) async {
  final ThemeData theme = buildFushiThemeData(
    scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
    textTheme: Typography.material2021().black,
  ).copyWith(visualDensity: density);
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: FushiGlassScope(
        child: Scaffold(
          body: Padding(padding: const EdgeInsets.all(16), child: child),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  final Map<String, Widget Function(bool dense)> fields =
      <String, Widget Function(bool dense)>{
        'FushiTextFieldControl': (bool dense) => FushiTextFieldControl(
          controller: TextEditingController(text: 'value'),
          decoration: InputDecoration(
            labelText: 'Label',
            helperText: 'helper',
            isDense: dense,
          ),
        ),
        'FushiTextFieldControl + OutlineInputBorder': (bool dense) =>
            FushiTextFieldControl(
              controller: TextEditingController(text: 'value'),
              decoration: InputDecoration(
                labelText: 'Label',
                isDense: dense,
                border: const OutlineInputBorder(),
              ),
            ),
        'FushiDropdownButtonFormField': (bool dense) =>
            FushiDropdownButtonFormField<int>(
              initialValue: 1,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: 'Label',
                isDense: dense,
                border: const OutlineInputBorder(),
              ),
              items: const <DropdownMenuItem<int>>[
                DropdownMenuItem<int>(value: 1, child: Text('one')),
              ],
              onChanged: (_) {},
            ),
        'FushiDropdownMenu': (bool dense) => FushiDropdownMenu<int>(
          label: const Text('Label'),
          initialSelection: 1,
          inputDecorationTheme: dense
              ? const InputDecorationThemeData(isDense: true)
              : null,
          dropdownMenuEntries: const <DropdownMenuEntry<int>>[
            DropdownMenuEntry<int>(value: 1, label: 'one'),
          ],
        ),
      };

  for (final VisualDensity density in <VisualDensity>[
    VisualDensity.compact,
    VisualDensity.standard,
  ]) {
    for (final MapEntry<String, Widget Function(bool)> field
        in fields.entries) {
      for (final bool dense in <bool>[false, true]) {
        testWidgets('${field.key} caption sits fully above the field '
            '(density ${density.vertical}, dense $dense)', (
          WidgetTester tester,
        ) async {
          await _pump(tester, density: density, child: field.value(dense));
          final Rect label = tester.getRect(find.text('Label').first);
          final Rect value = tester.getRect(
            find.text(field.key.startsWith('FushiTextField') ? 'value' : 'one'),
          );
          expect(label.height, greaterThan(8));
          expect(label.top, greaterThanOrEqualTo(16));
          expect(
            label.bottom,
            lessThanOrEqualTo(value.top),
            reason: 'the caption must not overlap the field it names',
          );
        });
      }
    }
  }
}
