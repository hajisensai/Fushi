import 'dart:io';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart';
import 'package:fushi/src/reader/reader_floating_ball.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

Future<void> _pump(
  WidgetTester tester, {
  double? ballSize,
  double? idleOpacity,
}) async {
  tester.view.physicalSize = const Size(400, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            ReaderFloatingBall(
              viewport: const Rect.fromLTWH(0, 40, 400, 700),
              actions: const <ReaderHeaderAction>[],
              dock: ReaderFloatingBallDock.right,
              verticalFraction: 0.5,
              ballSize: ballSize ?? kReaderFloatingBallSize,
              idleOpacity: idleOpacity ?? kReaderFloatingBallIdleOpacity,
              onDockChanged: (_, __) {},
            ),
          ],
        ),
      ),
    ),
  );
}

void main() {
  final Finder ball = find.byKey(
    const ValueKey<String>('fushi_reader_floating_ball_icon'),
  );

  testWidgets('ballSize and idleOpacity drive the collapsed ball', (
    WidgetTester tester,
  ) async {
    await _pump(tester, ballSize: 72, idleOpacity: 0.8);
    expect(tester.getSize(ball), const Size(72, 72));
    final Opacity idle = tester.widget<Opacity>(
      find.ancestor(of: ball, matching: find.byType(Opacity)).first,
    );
    expect(idle.opacity, 0.8);
  });

  testWidgets('defaults keep the factory size and opacity', (
    WidgetTester tester,
  ) async {
    await _pump(tester);
    expect(
      tester.getSize(ball),
      const Size(kReaderFloatingBallSize, kReaderFloatingBallSize),
    );
  });

  test('collapsed corner radius scales with the ball size', () {
    expect(
      readerFloatingBallCollapsedRadius(kReaderFloatingBallSize),
      kReaderFloatingBallCollapsedRadius,
    );
    expect(
      readerFloatingBallCollapsedRadius(kReaderFloatingBallMaxSize) /
          kReaderFloatingBallMaxSize,
      closeTo(
        kReaderFloatingBallCollapsedRadius / kReaderFloatingBallSize,
        1e-9,
      ),
    );
    // 解码宽度够最大球径的 4×，大球不糊。
    expect(
      kReaderFloatingBallMascotDecodeWidth,
      greaterThanOrEqualTo(4 * kReaderFloatingBallMaxSize),
    );
  });

  test('size / opacity prefs default, persist and clamp', () async {
    final Directory directory = Directory.systemTemp.createTempSync(
      'fushi_ball_size_',
    );
    final FushiDatabase database = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase(File('${directory.path}/p.sqlite'))),
    );
    final PreferencesRepository prefs = PreferencesRepository(database);
    try {
      await prefs.loadFromDb();
      expect(prefs.floatingBallSize, kReaderFloatingBallSize);
      expect(prefs.floatingBallIdleOpacity, kReaderFloatingBallIdleOpacity);
      await prefs.setFloatingBallSize(64);
      await prefs.setFloatingBallIdleOpacity(0.9);
      expect(prefs.floatingBallSize, 64);
      expect(prefs.floatingBallIdleOpacity, 0.9);
      await prefs.setFloatingBallSize(500);
      await prefs.setFloatingBallIdleOpacity(0);
      expect(prefs.floatingBallSize, kReaderFloatingBallMaxSize);
      expect(prefs.floatingBallIdleOpacity, kReaderFloatingBallMinIdleOpacity);
    } finally {
      prefs.dispose();
      await database.close();
      directory.deleteSync(recursive: true);
    }
  });
}
