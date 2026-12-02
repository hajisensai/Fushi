import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/lookup/overlay_bridge_handlers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  test('制卡桥在最终期限返回失败回执，不留下忙碌按钮', () async {
    final Completer<Map<String, Object?>> never =
        Completer<Map<String, Object?>>();

    final Map<String, Object?> reply = await runOverlayMineWithDeadline(
      () => never.future,
      timeout: const Duration(milliseconds: 40),
    );

    expect(reply['ankiConnect'], isFalse);
    expect(reply['noteId'], isNull);
    expect(reply['message'], t.game_card_capture_timeout);
  });

  test('制卡桥正常回执原样返回', () async {
    final Map<String, Object?> reply = await runOverlayMineWithDeadline(
      () async => <String, Object?>{'ankiConnect': true, 'noteId': 42},
      timeout: const Duration(milliseconds: 40),
    );

    expect(reply['ankiConnect'], isTrue);
    expect(reply['noteId'], 42);
  });
}
