// FushiInputMemo：输入按值没变就沿用上次的子树；输入、主题、界面语言变了照常重建。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_input_memo.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));
  tearDown(() => LocaleSettings.setLocale(AppLocale.en));

  testWidgets('父级重建：输入同值不重建，变了才重建', (WidgetTester tester) async {
    int builds = 0;
    Future<void> pump(List<Object?> inputs, {Color? color}) =>
        tester.pumpWidget(
          MaterialApp(
            themeAnimationDuration: Duration.zero,
            theme: ThemeData(scaffoldBackgroundColor: color ?? Colors.white),
            home: FushiInputMemo(
              inputs: inputs,
              builder: (BuildContext context) {
                builds++;
                return ColoredBox(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  child: Text('${inputs.first} ${t.dialog_cancel}'),
                );
              },
            ),
          ),
        );
    List<Object?> inputs(int n) => <Object?>[
      n,
      <int>[1, 2],
      <int, int>{1: n},
      null,
    ];

    await pump(inputs(1));
    expect(builds, 1);
    await pump(inputs(1));
    expect(builds, 1, reason: '列表 / map 换了对象、内容没变');
    await pump(inputs(2));
    expect(builds, 2);
    expect(find.textContaining('2 '), findsOneWidget);

    await pump(inputs(2), color: Colors.black);
    expect(builds, 3, reason: '主题变了');
    LocaleSettings.setLocale(AppLocale.zhCn);
    await pump(inputs(2), color: Colors.black);
    expect(builds, 4, reason: '界面语言变了');
    expect(find.text('2 ${t.dialog_cancel}'), findsOneWidget);
  });

  test('sameInputs：逐项比内容，长度 / 缺项 / 类型不同都算变', () {
    expect(FushiInputMemo.sameInputs(<Object?>[], <Object?>[]), isTrue);
    expect(FushiInputMemo.sameInputs(<int>[1], <int>[1, 2]), isFalse);
    expect(
      FushiInputMemo.sameInputs(
        <String, int?>{'a': null},
        <String, int?>{'b': null},
      ),
      isFalse,
    );
    expect(FushiInputMemo.sameInputs(<int>[1], null), isFalse);
    expect(
      FushiInputMemo.sameInputs(<Object?>[(1, 'x')], <Object?>[(1, 'x')]),
      isTrue,
    );
  });
}
