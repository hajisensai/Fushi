import 'dart:io';

import 'package:flutter/services.dart' show ByteData, FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/pages/implementations/home_widget_frame.dart';
import 'package:fushi/src/pages/implementations/home_widget_rows.dart';

import '../helpers/home_widget_stat.dart';

typedef _Stat = ({String value, String label});

const _Stat _watch = (value: '12 Std. 34 Min.', label: 'Ansehen');
const _Stat _mined = (value: '7', label: 'Erstellte Karten');
const _Stat _streak = (value: '3 Tage', label: 'Serie');
const List<_Stat> _german = <_Stat>[_watch, _mined, _streak];
const List<_Stat> _russian = <_Stat>[
  (value: '12 ч 34 мин.', label: 'Просмотр'),
  (value: '7', label: 'Создано карточек'),
  (value: '3 дн.', label: 'Серия дней'),
];

const Key _card = ValueKey<String>('stat-card');

Future<void> _pump(
  WidgetTester tester,
  Size size, {
  List<_Stat> stats = _german,
  int? nonZeroCount,
  TextScaler scaler = TextScaler.noScaling,
  String language = 'de',
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(fontFamily: 'StatRoboto'),
      locale: Locale(language),
      supportedLocales: const <Locale>[Locale('de'), Locale('ru')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Scaffold(
        body: Center(
          child: MediaQuery(
            data: MediaQueryData(textScaler: scaler),
            child: SizedBox.fromSize(
              key: _card,
              size: size,
              child: HomeWidgetStyle(
                foreground: Colors.black,
                muted: Colors.grey,
                accent: Colors.blue,
                dense: false,
                child: HomeWidgetStatGrid(
                  stats: stats,
                  nonZeroCount: nonZeroCount,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

void _expectWhole(WidgetTester tester, _Stat stat) {
  final Finder cell = find.byWidgetPredicate(
    (Widget w) => w is HomeWidgetStat && w.label == stat.label,
  );
  expect(tester.widget<HomeWidgetStat>(cell).value, stat.value);
  expectWholeStat(tester, cell, find.byKey(_card));
}

class _NonlinearScaler extends TextScaler {
  const _NonlinearScaler();

  @override
  double scale(double fontSize) => fontSize + (fontSize - 1).clamp(0.0, 10.0);

  @override
  double get textScaleFactor => 1;
}

void main() {
  setUpAll(() async {
    final String fonts =
        '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
    final FontLoader loader = FontLoader('StatRoboto');
    for (final String weight in <String>['Regular', 'Bold']) {
      final String name = 'Roboto-$weight.ttf';
      final File file = <File>[
        File('$fonts/$name'),
        File('$fonts/${name.toLowerCase()}'),
      ].firstWhere((File f) => f.existsSync());
      loader.addFont(
        Future<ByteData>.value(ByteData.sublistView(await file.readAsBytes())),
      );
    }
    await loader.load();
  });

  for (final String language in <String>['de', 'ru']) {
    final List<_Stat> stats = language == 'de' ? _german : _russian;
    testWidgets('Today $language duration fits a 240px card', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        const Size(240, 60),
        stats: stats,
        language: language,
      );
      _expectWhole(tester, stats.first);
    });
    testWidgets('Today $language keeps three columns when wide', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        const Size(510, 60),
        stats: stats,
        language: language,
      );
      for (final _Stat stat in stats) {
        _expectWhole(tester, stat);
      }
      expect(find.byType(PageView), findsNothing);
    });
  }
  testWidgets('Today duration fits at 150% text size', (
    WidgetTester tester,
  ) async {
    await _pump(
      tester,
      const Size(340, 86),
      scaler: const TextScaler.linear(1.5),
    );
    _expectWhole(tester, _watch);
  });
  testWidgets('Today duration fits even in a single narrow column', (
    WidgetTester tester,
  ) async {
    await _pump(tester, const Size(90, 60));
    _expectWhole(tester, _watch);
  });

  testWidgets('Today reduces columns before shrinking text', (
    WidgetTester tester,
  ) async {
    // Two rows allow all three values in two columns without reducing their size.
    await _pump(tester, const Size(250, 94));
    expect(find.byType(PageView), findsNothing);
    for (final _Stat stat in _german) {
      _expectWhole(tester, stat);
    }
    expect(
      tester.getTopLeft(find.text(_streak.value)).dy,
      greaterThan(tester.getTopLeft(find.text(_watch.value)).dy),
    );
    final Size natural = tester.getSize(find.text(_watch.value));
    final double width = tester
        .getRect(find.byType(HomeWidgetStat).first)
        .width;
    expect(width, greaterThanOrEqualTo(natural.width));
  });

  testWidgets('Today accounts for nonlinear scaling and long labels', (
    WidgetTester tester,
  ) async {
    const List<_Stat> stats = <_Stat>[
      (value: '1', label: 'Создано карточек'),
      (value: '2', label: 'Просмотр'),
    ];
    await _pump(
      tester,
      const Size(330, 80),
      stats: stats,
      language: 'ru',
      scaler: const _NonlinearScaler(),
    );
    expect(find.byType(PageView), findsOneWidget);
    _expectWhole(tester, stats.first);
  });

  testWidgets('Today pages keep every statistic reachable and resize cleanly', (
    WidgetTester tester,
  ) async {
    const Size small = Size(170, 60);
    await _pump(tester, small);
    _expectWhole(tester, _watch);
    expect(find.byType(PageView), findsOneWidget);
    await tester.drag(find.byType(PageView), const Offset(-120, 0));
    await tester.pumpAndSettle();
    _expectWhole(tester, _mined);
    await tester.tap(
      find.byKey(const ValueKey<String>('home-today-stat-dot-2')),
    );
    await tester.pumpAndSettle();
    _expectWhole(tester, _streak);
    await _pump(tester, const Size(520, 90));
    expect(find.byType(PageView), findsNothing);
    for (final _Stat stat in _german) {
      _expectWhole(tester, stat);
    }
  });

  testWidgets(
    'Today keeps a short value at the requested size under a long label',
    (WidgetTester tester) async {
      const _Stat stat = (value: '7', label: 'Создано карточек');
      await _pump(
        tester,
        const Size(95, 90),
        stats: const <_Stat>[stat],
        language: 'ru',
        scaler: const TextScaler.linear(2),
      );
      _expectWhole(tester, stat);
      final Finder number = find.text(stat.value);
      expect(
        tester.getRect(number).width,
        closeTo(tester.getSize(number).width, 0.5),
      );
    },
  );

  testWidgets('Today 200% text and tight cards keep the leading value', (
    WidgetTester tester,
  ) async {
    for (final Size size in const <Size>[
      Size(200, 90),
      Size(80, 80),
      Size(120, 34),
    ]) {
      await _pump(
        tester,
        size,
        stats: _russian,
        language: 'ru',
        scaler: const TextScaler.linear(2),
      );
      _expectWhole(tester, _russian.first);
    }
  });

  testWidgets(
    'Today omits trailing zeros before paging and handles empty input',
    (WidgetTester tester) async {
      const _Stat zero = (value: '0', label: 'Erstellte Karten');
      const Size size = Size(170, 60);
      await _pump(
        tester,
        size,
        stats: const <_Stat>[_watch, zero],
        nonZeroCount: 1,
      );
      _expectWhole(tester, _watch);
      expect(find.text(zero.label), findsNothing);
      expect(find.byType(PageView), findsNothing);
      await _pump(
        tester,
        size,
        stats: const <_Stat>[zero, (value: '0 Min.', label: 'Ansehen')],
        nonZeroCount: 0,
      );
      _expectWhole(tester, zero);
      expect(find.byType(PageView), findsNothing);
      await _pump(tester, size, stats: const <_Stat>[]);
      expect(find.byType(HomeWidgetStat), findsNothing);
    },
  );
}
