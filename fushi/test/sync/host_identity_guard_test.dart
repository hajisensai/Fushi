/// 批 3 B5：互联 host 身份只有一个口径（`HostIdentity`，
/// `packages/fushi_engine/lib/sync/host_identity.dart`）。
///
/// 此前各处自造身份：`remoteDictionaryHostIdOf` 的 `hostId ?? url`、视频遥控封面缓存
/// 与远端书来源各写一份「hostId，没有就用地址」、基线作用域又一份按凭据认领——同一台
/// 老 host 在不同子系统里是不同的键，学到 hostId 后各自成孤儿。这里把这类写法收死：
///
/// - `hostId ??`（拿别的东西顶 hostId = 自造身份）：只有 `copyWith` 的
///   `hostId ?? this.hostId` 不是身份判断。
/// - `.hostId == null`（按单行判「有没有身份」，跳过认领）：要判这行带没带 hostId 用
///   `HostIdentity.ownHostIdOf`，要判是哪台 host 用 `HostIdentity.of`。
///
/// 扫 `fushi/lib` 与 `packages/*/lib` 的手写 Dart（生成文件除外），注释行不算。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

final RegExp _fallback = RegExp(r'\bhostId\s*\?\?(?!\s*this\.hostId\b)');
final RegExp _nullCheck = RegExp(r'\.hostId\s*==\s*null\b');

const String _home = 'packages/fushi_engine/lib/sync/host_identity.dart';

List<Directory> _roots(Directory repo) => <Directory>[
  Directory(p.join(repo.path, 'fushi', 'lib')),
  for (final FileSystemEntity e in Directory(
    p.join(repo.path, 'packages'),
  ).listSync())
    if (e is Directory && Directory(p.join(e.path, 'lib')).existsSync())
      Directory(p.join(e.path, 'lib')),
];

bool _generated(String path) =>
    path.endsWith('.g.dart') ||
    path.endsWith('.freezed.dart') ||
    path.endsWith('.mocks.dart');

void main() {
  test('hostId 兜底与单行判空只许出现在 HostIdentity', () {
    final Directory repo = Directory.current.parent;
    expect(
      File(p.join(repo.path, _home)).existsSync(),
      isTrue,
      reason: '测试要从 fushi/ 目录跑',
    );
    final List<String> offenders = <String>[];
    int scanned = 0;
    for (final Directory root in _roots(repo)) {
      for (final FileSystemEntity e in root.listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart') || _generated(e.path)) {
          continue;
        }
        final String rel = p
            .relative(e.path, from: repo.path)
            .replaceAll(r'\', '/');
        if (rel == _home) continue;
        scanned++;
        final List<String> lines = e.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          final String line = lines[i].trimLeft();
          if (line.startsWith('//')) continue;
          if (_fallback.hasMatch(line) || _nullCheck.hasMatch(line)) {
            offenders.add('$rel:${i + 1}: ${line.trim()}');
          }
        }
      }
    }
    expect(scanned, greaterThan(100), reason: '扫描范围不对');
    expect(
      offenders,
      isEmpty,
      reason:
          '互联 host 身份只经 HostIdentity.of（判这行带没带 hostId 用 '
          'HostIdentity.ownHostIdOf），不在调用点拿 URL / 别的值顶 hostId：\n'
          '${offenders.join('\n')}',
    );
  });

  test('守卫的正则认得出两种写法、放过 copyWith', () {
    expect(_fallback.hasMatch('final String id = u.hostId ?? u.url;'), isTrue);
    expect(_fallback.hasMatch('hostId: hostId ?? this.hostId,'), isFalse);
    expect(_nullCheck.hasMatch('if (row.hostId == null) return;'), isTrue);
    expect(_nullCheck.hasMatch('if (hostId == null) return;'), isFalse);
  });
}
