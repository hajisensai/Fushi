import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart' show NativeDatabase;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/misc/storage_readonly_notice.dart';
import 'package:fushi_core/fushi_core.dart';

import '../../../tool/platform_channels/manifest.dart' show AndroidEngine;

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

  test('每个有界面的 Dart 入口都装同一份顶层错误钩子', () {
    // 入口清单从平台通道清单（[AndroidEngine]，唯一登记 Dart 入口的地方）派生，不手抄：
    // 新增 / 删除入口时这里自动跟上。不装钩子的入口必须在此逐个写明理由。
    const Map<AndroidEngine, String> noUiEngines = <AndroidEngine, String>{
      AndroidEngine.srsWriteHost:
          '无界面的复习写入引擎：不 runApp，按 Primary 打开复习库，'
          '没有只读拒绝可吸收',
    };
    final List<String> entries = <String>[
      for (final AndroidEngine e in AndroidEngine.values)
        if (!noUiEngines.containsKey(e)) e.dartLibrary,
    ];
    expect(entries, contains('lib/main.dart'));
    for (final String entry in entries) {
      // 根库 main.dart 只装配受限能力，钩子在两个根库共用的 app_main.dart。
      final String source = entry == 'lib/main.dart'
          ? 'lib/app_main.dart'
          : entry;
      final String src = File(source).readAsStringSync();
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
