import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart'
    show FushiAppleColors, appleColorsOf;
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show FushiAlertDialog, FushiDropdownButtonFormField;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:material_ui/material_ui.dart';

/// 表单 / 弹窗里同一组资料是一张分组卡、每个字段一行（用户以 iPhone 为准）。
///
/// 弹窗是最容易坏的宿主：AlertDialog 的 IntrinsicWidth 会问到行里的 LayoutBuilder
/// （BUG-3501），分组末尾的组间距也会在正文底下多留一截。
class _Skin {
  const _Skin(
    this.name,
    this.brightness, {
    this.apple = false,
    this.eink = false,
  });

  final String name;
  final Brightness brightness;
  final bool apple;
  final bool eink;

  /// 内容层是不是 iPhone 表单行（墨水屏走 Material 分支）。
  bool get formRows => !eink;

  ThemeData get theme => buildFushiThemeData(
    scheme: ColorScheme.fromSeed(
      seedColor: Colors.teal,
      brightness: brightness,
    ),
    textTheme: brightness == Brightness.dark
        ? Typography.material2021().white
        : Typography.material2021().black,
    glass: FushiGlassMaterial.off,
    glassDesign: apple,
    eink: eink,
  );
}

const List<_Skin> _skins = <_Skin>[
  _Skin('Fushi 浅色', Brightness.light),
  _Skin('Fushi 深色', Brightness.dark),
  _Skin('Apple 浅色', Brightness.light, apple: true),
  _Skin('Apple 深色', Brightness.dark, apple: true),
  _Skin('墨水屏', Brightness.light, eink: true),
];

Future<void> _pump(
  WidgetTester tester,
  _Skin skin,
  Widget child, {
  Size size = const Size(390, 844),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: skin.theme,
      home: FushiGlassScope(
        child: Scaffold(body: Center(child: child)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Rect _field(WidgetTester tester, String key) => tester.getRect(
  find.descendant(
    of: find.byKey(ValueKey<String>(key)),
    matching: find.byType(EditableText),
  ),
);

void main() {
  for (final _Skin skin in _skins) {
    for (final Size size in const <Size>[Size(390, 844), Size(1280, 800)]) {
      testWidgets('${skin.name} ${size.width.toInt()}：弹窗里的分组不溢出、不抛错', (
        WidgetTester tester,
      ) async {
        await _pump(
          tester,
          skin,
          size: size,
          FushiAlertDialog(
            title: const Text('添加服务器'),
            scrollable: true,
            content: SettingsFieldGroup(
              bottomSpacing: 0,
              footnote: '组下说明',
              fields: <Widget>[
                const FushiTextField(
                  key: ValueKey<String>('address'),
                  labelText: '地址',
                  hintText: 'https://example.com',
                ),
                const FushiTextField(
                  key: ValueKey<String>('port'),
                  labelText: '端口',
                  keyboardType: TextInputType.number,
                  suffixText: '号',
                ),
                FushiDropdownButtonFormField<int>(
                  key: const ValueKey<String>('kind'),
                  initialValue: 1,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: '类型',
                    helperText: '类型说明',
                  ),
                  items: const <DropdownMenuItem<int>>[
                    DropdownMenuItem<int>(value: 1, child: Text('甲')),
                    DropdownMenuItem<int>(value: 2, child: Text('乙')),
                  ],
                  onChanged: (_) {},
                ),
                AdaptiveSettingsSwitchRow(
                  title: '允许明文',
                  value: true,
                  onChanged: (_) {},
                ),
                SettingsGroupField(
                  field: const FushiTextField(
                    key: ValueKey<String>('token'),
                    labelText: '令牌',
                    obscureText: true,
                  ),
                  trailing: IconButton(
                    key: const ValueKey<String>('paste'),
                    onPressed: () {},
                    icon: const Icon(Icons.paste),
                  ),
                ),
              ],
            ),
            actions: <Widget>[
              TextButton(onPressed: () {}, child: const Text('取消')),
            ],
          ),
        );
        expect(tester.takeException(), isNull);
        expect(find.text('组下说明'), findsOneWidget);
        expect(find.text('类型说明'), findsOneWidget);

        final Rect card = tester.getRect(find.byType(SettingsFieldGroup));
        double previousBottom = card.top;
        for (final String key in <String>['address', 'port', 'kind', 'token']) {
          final Rect row = tester.getRect(find.byKey(ValueKey<String>(key)));
          expect(row.left, greaterThanOrEqualTo(card.left - 0.5), reason: key);
          expect(row.right, lessThanOrEqualTo(card.right + 0.5), reason: key);
          expect(row.top, greaterThanOrEqualTo(previousBottom - 0.5));
          previousBottom = row.bottom;
        }
        final Rect paste = tester.getRect(
          find.byKey(const ValueKey<String>('paste')),
        );
        expect(paste.left, greaterThanOrEqualTo(_field(tester, 'token').right));
        expect(paste.right, lessThanOrEqualTo(card.right + 0.5));

        for (final String key in <String>['address', 'port', 'token']) {
          expect(
            FushiAppleFormRowScope.of(
              tester.element(
                find.descendant(
                  of: find.byKey(ValueKey<String>(key)),
                  matching: find.byType(EditableText),
                ),
              ),
            ),
            skin.formRows,
            reason: '$key 应按表单行排（不画自己的填充框）；墨水屏走 Material 填充框',
          );
        }
        if (skin.apple) {
          // 分组卡与弹窗面板不同色：深色弹窗里分组底抬一级。
          final FushiAppleColors page = appleColorsOf(
            tester.element(find.byType(Scaffold)),
          );
          expect(
            appleColorsOf(
              tester.element(find.byType(SettingsFieldGroup)),
            ).secondaryGroupedBackground,
            skin.brightness == Brightness.dark
                ? page.tertiaryGroupedBackground
                : page.secondaryGroupedBackground,
          );
        }
        // 组间距不留在弹窗正文底下：说明文字就是分组的最后一样东西。
        expect(
          tester.getRect(find.byType(SettingsFieldGroup)).bottom,
          lessThan(tester.getRect(find.text('组下说明')).bottom + 24),
        );
      });
    }

    testWidgets('${skin.name}：下拉行与 SettingsCardBody 的左右基线', (
      WidgetTester tester,
    ) async {
      int? picked;
      await _pump(
        tester,
        skin,
        SizedBox(
          width: 360,
          child: FushiCard(
            key: const ValueKey<String>('card'),
            padding: EdgeInsets.zero,
            child: SettingsCardBody(
              children: <Widget>[
                const Text('卡片标题'),
                SettingsGroupRows.fields(
                  leadingDivider: true,
                  fields: <Widget>[
                    const FushiTextField(
                      key: ValueKey<String>('name'),
                      labelText: '名称',
                    ),
                    FushiDropdownButtonFormField<int>(
                      key: const ValueKey<String>('kind'),
                      initialValue: 1,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: '类型'),
                      items: const <DropdownMenuItem<int>>[
                        DropdownMenuItem<int>(value: 1, child: Text('甲')),
                        DropdownMenuItem<int>(value: 2, child: Text('乙')),
                      ],
                      onChanged: (int? v) => picked = v,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final Rect card = tester.getRect(
        find.byKey(const ValueKey<String>('card')),
      );
      final Rect rows = tester.getRect(find.byType(SettingsGroupRows));
      expect(rows.width, closeTo(card.width, 2), reason: '成组的行铺到卡片两边');
      expect(
        tester.getRect(find.text('卡片标题')).left,
        closeTo(rows.left + 16, 1),
        reason: '其余内容按行文字基线缩进',
      );
      if (skin.formRows) {
        // 左标题、右当前值，同一行。
        final Rect label = tester.getRect(find.text('类型'));
        final Rect value = tester.getRect(find.text('甲'));
        expect(value.left, greaterThan(label.right));
        expect(value.center.dy, closeTo(label.center.dy, 6));
      }
      await tester.tap(find.text('甲').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('乙').last);
      await tester.pumpAndSettle();
      expect(picked, 2);
      expect(tester.takeException(), isNull);
    });
  }
}
