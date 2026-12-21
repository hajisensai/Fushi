// 原生笔顺格（拍板台 MrB2IVwbj_）：每个汉字一格、逐笔画完、复合词依次、点格重播、署名固定显示、
// 数据没就绪时按需起下载且不画格；SrsFushiCardView 在外观开关或词条区块 strokes 选项打开时画。
import 'dart:io';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/srs/srs_kanji_stroke_tiles.dart';
import 'package:fushi/src/srs/kanji_stroke_library.dart';
import 'package:fushi/src/srs/kanji_strokes.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:material_ui/material_ui.dart';

/// 内存里的笔顺库：[ready] 为假时记下按需下载请求。
class _FakeLibrary extends KanjiStrokeLibrary {
  _FakeLibrary({required this.ready})
    : super(rootResolver: () async => '', assets: ModelAssetManager());

  bool ready;
  int ensureCalls = 0;

  final Map<String, String> _svgs = <String, String>{
    '平': File('test/srs/fixtures/kanjivg_05e73.svg').readAsStringSync(),
    '日': File('test/srs/fixtures/kanjivg_065e5.svg').readAsStringSync(),
  };

  @override
  Future<bool> isReady() async => ready;

  @override
  bool? get readyHint => ready;

  @override
  void ensureInBackground() => ensureCalls++;

  @override
  Future<KanjiStrokes?> strokesFor(String char) async {
    final String? svg = _svgs[char];
    return svg == null ? null : parseKanjiVgSvg(char, svg);
  }

  void becomeReady() {
    ready = true;
    notifyListeners();
  }
}

const SrsKanjiStrokeStyle _style = SrsKanjiStrokeStyle(
  size: 40,
  ink: Colors.black,
  activeInk: Colors.teal,
  number: Colors.teal,
  guide: Colors.grey,
  tile: Colors.white,
  radius: 8,
  credit: TextStyle(fontSize: 10),
);

Widget _host(KanjiStrokeLibrary lib, String text, {bool reduce = false}) =>
    ProviderScope(
      overrides: <Override>[kanjiStrokeLibraryProvider.overrideWithValue(lib)],
      child: TranslationProvider(
        child: MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: reduce),
            child: Scaffold(
              body: SrsKanjiStrokeTiles(text: text, style: _style),
            ),
          ),
        ),
      ),
    );

Finder _tile(int i) => find.byKey(ValueKey<String>('srs-kanji-stroke-tile-$i'));

/// 第 i 格的播放进度（AnimatedBuilder 的 animation 值）。
double _progress(WidgetTester tester, int i) {
  final AnimatedBuilder b = tester.widget<AnimatedBuilder>(
    find.byKey(ValueKey<String>('srs-kanji-stroke-anim-$i')),
  );
  return (b.listenable as Animation<double>).value;
}

void main() {
  test('查字只取本机单字几何数据，缺字不触发下载', () async {
    final _FakeLibrary library = _FakeLibrary(ready: true);
    Future<Map<String, Object?>?> load(String c) =>
        popupKanjiStrokes(<String, String>{'character': c}, library: library);
    expect((await load('平'))?['paths'], hasLength(5));
    for (final String c in <String>['', '平日', 'x', '外']) {
      expect(await load(c), isNull);
    }
    expect(library.ensureCalls, 0);
    library.dispose();
  });
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  testWidgets('每个有数据的汉字一格，复合词依次播完，署名固定显示', (WidgetTester tester) async {
    final _FakeLibrary lib = _FakeLibrary(ready: true);
    // 「平」「日」有数据；「和」KanjiVG 里没有（这里的假库没有）不出格；假名跳过。
    await tester.pumpWidget(_host(lib, '平和な日'));
    await tester.pump();
    await tester.pump();
    expect(_tile(0), findsOneWidget);
    expect(_tile(1), findsOneWidget);
    expect(_tile(2), findsNothing);
    expect(find.text(kKanjiVgAttribution), findsOneWidget);

    // 第一格（平，5 笔）播的时候第二格还没开始。
    await tester.pump(const Duration(milliseconds: 600));
    expect(_progress(tester, 0), greaterThan(0));
    expect(_progress(tester, 1), 0);
    // 平 5 笔 + 日 4 笔，每笔 long + micro。
    await tester.pump(const Duration(seconds: 3));
    expect(_progress(tester, 0), 1);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(_progress(tester, 1), 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点格只重播那一格；Enter 同样触发；没轮到的格直接画全', (WidgetTester tester) async {
    final _FakeLibrary lib = _FakeLibrary(ready: true);
    await tester.pumpWidget(_host(lib, '平日'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // 第一格还在播时点第二格：第一格画全，第二格从头播。
    await tester.tap(_tile(1));
    await tester.pump();
    expect(_progress(tester, 0), 1);
    await tester.pump(const Duration(milliseconds: 200));
    final double mid = _progress(tester, 1);
    expect(mid, greaterThan(0));
    expect(mid, lessThan(1));
    await tester.pumpAndSettle();
    expect(_progress(tester, 1), 1);

    // 键盘：焦点到第一格，Enter 重播。
    Focus.of(
      tester.element(
        find.descendant(of: _tile(0), matching: find.byType(CustomPaint)).first,
      ),
    ).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 100));
    expect(_progress(tester, 0), lessThan(1));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('减弱动态效果：直接画全', (WidgetTester tester) async {
    final _FakeLibrary lib = _FakeLibrary(ready: true);
    await tester.pumpWidget(_host(lib, '日', reduce: true));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(_progress(tester, 0), 1);
  });

  testWidgets('数据未就绪：不画格、起按需下载；就绪后自动出现', (WidgetTester tester) async {
    final _FakeLibrary lib = _FakeLibrary(ready: false);
    await tester.pumpWidget(_host(lib, '平'));
    await tester.pump();
    await tester.pump();
    expect(_tile(0), findsNothing);
    expect(find.text(kKanjiVgAttribution), findsNothing);
    expect(lib.ensureCalls, 1);
    lib.becomeReady();
    await tester.pump();
    await tester.pump();
    expect(_tile(0), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('没有汉字的词条：什么都不画、也不起下载', (WidgetTester tester) async {
    final _FakeLibrary lib = _FakeLibrary(ready: false);
    await tester.pumpWidget(_host(lib, 'ひらがな'));
    await tester.pump();
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('srs-kanji-strokes')),
      findsNothing,
    );
    expect(lib.ensureCalls, 0);
  });
}
