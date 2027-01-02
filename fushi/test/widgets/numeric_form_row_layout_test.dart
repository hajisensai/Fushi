import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:material_ui/material_ui.dart';

/// Issue #6296：牌组设置等处的公共数值表单行（`FushiTextField` in `SettingsGroupRows.fields`）
/// 在德语长单位/长标签及放大字号下，以及聚焦出现清除钮、失焦恢复时，
/// 不得相互挤压、截断数字/单位或触发溢出。
void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.de));

  Widget buildHost({
    required TextEditingController controller,
    required String label,
    String? suffix,
    String? helper,
    double width = 360,
    double textScale = 1.0,
    bool glassDesign = false,
  }) {
    final ThemeData theme = buildFushiThemeData(
      scheme: ColorScheme.fromSeed(seedColor: Colors.blue),
      textTheme: Typography.material2021().black,
      glassDesign: glassDesign,
    );
    return TranslationProvider(
      child: MaterialApp(
        theme: theme,
        home: MediaQuery(
          data: MediaQueryData(
            size: Size(width, 800),
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: SettingsCardBody(
                  children: <Widget>[
                    SettingsGroupRows.fields(
                      fields: <Widget>[
                        FushiTextField(
                          key: const ValueKey<String>('num-field'),
                          controller: controller,
                          labelText: label,
                          helperText: helper,
                          suffixText: suffix,
                          keyboardType: TextInputType.number,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 测给定文本在当前 `EditableText` 样式与 `TextScaler` 下的单行渲染宽度。
  double measureEditableTextWidth(WidgetTester tester, String text) {
    final EditableText editable = tester.widget<EditableText>(
      find.byType(EditableText),
    );
    final BuildContext ctx = tester.element(find.byType(EditableText));
    final TextPainter painter = TextPainter(
      text: TextSpan(text: text, style: editable.style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(ctx),
      maxLines: 1,
    )..layout();
    final double w = painter.width;
    painter.dispose();
    return w;
  }

  testWidgets('#6296：德语长标签与长单位在 360dp 窄屏不挤压标签、不溢出', (
    WidgetTester tester,
  ) async {
    final TextEditingController ctrl = TextEditingController(text: '500');
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      buildHost(
        controller: ctrl,
        label: 'Wiederholungen pro Tag',
        suffix: 'Wiederholungen',
        width: 360,
        textScale: 1.0,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final Rect labelRect = tester.getRect(find.text('Wiederholungen pro Tag'));
    final Rect suffixRect = tester.getRect(find.text('Wiederholungen'));
    final Rect editableRect = tester.getRect(find.byType(EditableText));

    // 标签不得被挤成极窄竖条（至少应有充足阅读宽度，否则应换行成上下两行）。
    expect(
      labelRect.width,
      greaterThanOrEqualTo(120),
      reason: '德语标签宽度不应被固定宽输入框 + 长单位挤窄（实测 ${labelRect.width}）',
    );
    expect(suffixRect.right, lessThanOrEqualTo(360));
    expect(
      editableRect.width,
      greaterThanOrEqualTo(measureEditableTextWidth(tester, '500')),
      reason: '输入框宽度应完整容纳数字 500',
    );
    expect(labelRect.overlaps(editableRect), isFalse, reason: '标签与输入框不得重叠');
    expect(labelRect.overlaps(suffixRect), isFalse, reason: '标签与单位不得重叠');
    expect(editableRect.overlaps(suffixRect), isFalse, reason: '输入框与单位不得重叠');
  });

  testWidgets('#6296：放大字号（1.8x）+ 选中聚焦与失焦恢复，输入文字与单位不截断、不溢出', (
    WidgetTester tester,
  ) async {
    final TextEditingController ctrl = TextEditingController(text: '50000');
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      buildHost(
        controller: ctrl,
        label: 'Wiederholungen pro Tag',
        suffix: 'Wiederholungen',
        width: 360,
        textScale: 1.8,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    void verifyGeometry(String phase) {
      final Rect labelRect = tester.getRect(
        find.text('Wiederholungen pro Tag'),
      );
      final Rect suffixRect = tester.getRect(find.text('Wiederholungen'));
      final Rect editableRect = tester.getRect(find.byType(EditableText));
      final double textWidth = measureEditableTextWidth(tester, ctrl.text);

      expect(
        labelRect.width,
        greaterThanOrEqualTo(160),
        reason: '[$phase] 1.8x 字号下标签应保有充足宽度（实测 ${labelRect.width}）',
      );
      expect(
        editableRect.width,
        greaterThanOrEqualTo(textWidth),
        reason:
            '[$phase] 1.8x 字号下输入框宽度(${editableRect.width})应容纳数字宽度($textWidth)',
      );
      expect(
        suffixRect.right,
        lessThanOrEqualTo(360),
        reason: '[$phase] 单位不得越出 360dp 行边界（right=${suffixRect.right}）',
      );
      expect(labelRect.overlaps(editableRect), isFalse);
      expect(labelRect.overlaps(suffixRect), isFalse);
      expect(editableRect.overlaps(suffixRect), isFalse);
    }

    // 1. 失焦初态
    verifyGeometry('unfocused-initial');

    // 2. 聚焦选中（出现清除钮）
    await tester.tap(find.byType(EditableText));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    verifyGeometry('focused');

    // 3. 失焦恢复
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    verifyGeometry('unfocused-after-blur');
  });

  testWidgets('#6296：中文短数字行（500 次 / 40 次）按内容算宽且在 1.6x 放大字号下清晰不挤', (
    WidgetTester tester,
  ) async {
    await LocaleSettings.setLocale(AppLocale.zhCn);
    final TextEditingController ctrl = TextEditingController(text: '500');
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      buildHost(
        controller: ctrl,
        label: '每日复习上限',
        suffix: '次',
        width: 360,
        textScale: 1.6,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final Rect labelRect = tester.getRect(find.text('每日复习上限'));
    final Rect suffixRect = tester.getRect(find.text('次'));
    final Rect editableRect = tester.getRect(find.byType(EditableText));
    final double textWidth = measureEditableTextWidth(tester, '500');

    expect(labelRect.width, greaterThanOrEqualTo(120));
    expect(editableRect.width, greaterThanOrEqualTo(textWidth));
    expect(suffixRect.right, lessThanOrEqualTo(360));
    expect(labelRect.overlaps(editableRect), isFalse);
    expect(labelRect.overlaps(suffixRect), isFalse);
  });

  testWidgets('#6296：Apple 皮肤下同样遵循动态宽与聚焦/失焦稳定', (WidgetTester tester) async {
    final TextEditingController ctrl = TextEditingController(text: '40');
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      buildHost(
        controller: ctrl,
        label: 'Maximale tägliche Karten',
        suffix: 'Karten',
        width: 360,
        textScale: 1.6,
        glassDesign: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.byType(EditableText));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final Rect labelRect = tester.getRect(
      find.text('Maximale tägliche Karten'),
    );
    final Rect suffixRect = tester.getRect(find.text('Karten'));
    final Rect editableRect = tester.getRect(find.byType(EditableText));
    expect(labelRect.width, greaterThanOrEqualTo(140));
    expect(
      editableRect.width,
      greaterThanOrEqualTo(measureEditableTextWidth(tester, '40')),
    );
    expect(suffixRect.right, lessThanOrEqualTo(360));
    expect(labelRect.overlaps(editableRect), isFalse);
    expect(labelRect.overlaps(suffixRect), isFalse);
  });

  testWidgets('#6296：聚焦并键入更长数值触发换行时保持焦点且不丢输入', (WidgetTester tester) async {
    final TextEditingController ctrl = TextEditingController();
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      buildHost(
        controller: ctrl,
        label: '额外复习上限',
        suffix: '次',
        width: 360,
        textScale: 1.0,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(EditableText), '20');
    await tester.pumpAndSettle();
    expect(ctrl.text, '20');

    await tester.enterText(find.byType(EditableText), '1234567890');
    await tester.pumpAndSettle();
    expect(ctrl.text, '1234567890');
    expect(tester.takeException(), isNull);
  });
}
