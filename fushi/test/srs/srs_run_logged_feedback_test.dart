// BUG-5834（反馈 6Hgyqg-wwm）：srsRunLogged 失败只记日志、不告诉用户，复习库打不开时「导入 .apkg」等按钮
// 点了没反应。这里锁住：失败一定经提示出口告诉用户，换代状态说状态本身，成功不提示。
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi_engine/srs/srs_storage.dart'
    show SrsLegacyMainDatabasePending;

void main() {
  final List<String> shown = <String>[];

  setUp(() {
    shown.clear();
    debugSrsActionFailureSink = shown.add;
  });
  tearDown(() => debugSrsActionFailureSink = null);

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('body 抛错：提示用户（「没成功」+ 原因首行）', () async {
    srsRunLogged('Test.fail', () async => throw StateError('boom\nstack'));
    await settle();
    expect(shown, hasLength(1));
    expect(shown.single, startsWith(t.srs_action_failed));
    expect(shown.single, contains('boom'));
    expect(shown.single, isNot(contains('stack')));
  });

  test('旧主库待搬：提示说状态本身', () async {
    srsRunLogged(
      'Test.legacy',
      () async => throw const SrsLegacyMainDatabasePending(),
    );
    await settle();
    expect(shown, <String>[t.srs_gen4_legacy_main_db_import]);
  });

  test('body 成功：不提示', () async {
    final Completer<void> done = Completer<void>();
    srsRunLogged('Test.ok', () async => done.complete());
    await done.future;
    await settle();
    expect(shown, isEmpty);
  });
}
