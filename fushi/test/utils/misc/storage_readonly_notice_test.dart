import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/misc/storage_readonly_notice.dart';
import 'package:fushi_core/fushi_core.dart' show StorageReadonlyException;

void main() {
  test('只读拒绝认得出；别的错误不认', () {
    const StorageReadonlyException ro = StorageReadonlyException('UPDATE x');
    expect(isStorageReadonlyError(ro), isTrue);
    // 包装链（变更集失败包着的只读拒绝）由 ctl_library_agent_routes_test 走真实路径覆盖。
    expect(isStorageReadonlyError(StateError('x')), isFalse);
  });

  test('界面没人接的只读拒绝翻成一次提示；短时间内连着被拒只提示一次', () {
    final List<String> shown = <String>[];
    DateTime at = DateTime.utc(2026, 11, 29, 12);
    bool notice(Object e) =>
        noticeStorageReadonly(e, now: () => at, show: shown.add);

    expect(notice(StateError('x')), isFalse);
    expect(shown, isEmpty);
    expect(notice(const StorageReadonlyException('INSERT a')), isTrue);
    expect(notice(const StorageReadonlyException('INSERT b')), isTrue);
    expect(shown, hasLength(1));
    at = at.add(const Duration(seconds: 3));
    expect(notice(const StorageReadonlyException('INSERT c')), isTrue);
    expect(shown, hasLength(2));
  });

  test('应用的三个顶层错误钩子都先问只读映射', () {
    final String src = File('lib/main.dart').readAsStringSync();
    expect(
      'noticeStorageReadonly('.allMatches(src).length,
      3,
      reason:
          'FlutterError.onError / PlatformDispatcher.onError / zone 三处都要先过 '
          'noticeStorageReadonly：界面入口不预判只读，写入层的拒绝在这里翻成提示。',
    );
  });
}
