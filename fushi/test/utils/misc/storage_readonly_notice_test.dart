import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart' show NativeDatabase;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/misc/storage_readonly_notice.dart';
import 'package:fushi_core/fushi_core.dart';

void main() {
  test('只读拒绝认得出；别的错误不认', () {
    const StorageReadonlyException ro = StorageReadonlyException('UPDATE x');
    expect(isStorageReadonlyError(ro), isTrue);
    // 包装链（变更集失败包着的只读拒绝）由 ctl_library_agent_routes_test 走真实路径覆盖。
    expect(isStorageReadonlyError(StateError('x')), isFalse);
  });

  test('提示短时间内连着出只出一次', () {
    final List<String> shown = <String>[];
    DateTime at = DateTime.utc(2026, 11, 29, 12);
    void notice() => showStorageReadonlyNotice(now: () => at, show: shown.add);

    notice();
    notice();
    expect(shown, hasLength(1));
    at = at.add(const Duration(seconds: 3));
    notice();
    expect(shown, hasLength(2));
  });

  test('判据上的写入拒绝在拒绝那一刻就出提示——调用方吞掉异常也一样', () async {
    bool readonly = false;
    final StorageReadonlyAuthority authority = StorageReadonlyAuthority(
      () => readonly,
    );
    addTearDown(authority.close);
    final List<String> shown = <String>[];
    DateTime at = DateTime.utc(2026, 11, 29, 13);
    final StreamSubscription<StorageReadonlyException> sub =
        showStorageReadonlyRejections(
          authority,
          now: () => at,
          show: shown.add,
        );
    addTearDown(sub.cancel);
    ManagedFileWrites.install(authority);
    addTearDown(ManagedFileWrites.uninstallForTesting);

    final FushiDatabase db = FushiDatabase.forTesting(
      NativeDatabase.memory(),
      access: StorageWriteAccess.gated(authority),
    );
    addTearDown(db.close);
    readonly = true;
    authority.refresh();

    // 吞异常的调用方：catch 住什么都不做。
    try {
      await db.customStatement('INSERT INTO t VALUES (1)');
    } on Object {
      // 故意吞掉
    }
    await pumpEventQueue();
    expect(shown, hasLength(1));

    // 受管文件写入口走同一道门、同一个提示。
    at = at.add(const Duration(seconds: 3));
    try {
      ManagedFileWrites.ensureWritable('cover');
    } on StorageReadonlyException {
      // 故意吞掉
    }
    await pumpEventQueue();
    expect(shown, hasLength(2));
  });

  test('顶层钩子吸收只读拒绝，别的错误不吸收', () {
    expect(
      absorbStorageReadonlyError(const StorageReadonlyException('INSERT a')),
      isTrue,
    );
    expect(absorbStorageReadonlyError(StateError('x')), isFalse);
  });

  test('四个有界面的入口都装同一份顶层错误钩子', () {
    for (final String entry in <String>[
      'lib/main.dart',
      'lib/popup_main.dart',
      'lib/floating_dict_main.dart',
      'lib/second_screen_main.dart',
    ]) {
      final String src = File(entry).readAsStringSync();
      expect(
        src.contains('installTopLevelErrorHooks(') &&
            src.contains('topLevelZoneErrorHandler('),
        isTrue,
        reason:
            '$entry 要过 installTopLevelErrorHooks / topLevelZoneErrorHandler',
      );
      expect(
        RegExp(
          r'FlutterError\.onError\s*=|PlatformDispatcher\.instance\.onError\s*=',
        ).hasMatch(src),
        isFalse,
        reason: '$entry 不另装顶层钩子（只读拒绝会绕过吸收）',
      );
    }
  });
}
