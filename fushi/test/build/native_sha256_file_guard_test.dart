// 守卫：大文件 SHA-256 统一走 `fushi_compute` 的原生实现
// （`ffcSha256File` / `ffcSha256FileSync` / `FfcSha256Hasher`），禁止新增
// `sha256.bind(...)` 或 `sha256.startChunkedConversion(...)`（#5591）。
//
// 仅保留确实尚未直接依赖 `fushi_compute` 的极少数例外；一旦迁移，请同步移出白名单。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_mask.dart' show maskComments;

const Set<String> _kAllowedLegacySha256Sites = <String>{
  // fushi_server 尚未直接依赖 fushi_compute（仅通过 fushi_engine 间接引入）。
  'packages/fushi_server/lib/src/self_update/server_self_updater.dart',
};

final RegExp _legacySha256Pattern = RegExp(
  r'\bsha256\s*\.\s*(?:bind|startChunkedConversion)\s*\(',
);

void main() {
  test('禁止新增 Dart sha256.bind / sha256.startChunkedConversion 整文件哈希', () {
    final Directory repoRoot = Directory.current.parent;
    final List<Directory> scanRoots = <Directory>[
      Directory('${repoRoot.path}/fushi/lib'),
      for (final FileSystemEntity entity in Directory(
        '${repoRoot.path}/packages',
      ).listSync())
        if (entity is Directory && Directory('${entity.path}/lib').existsSync())
          Directory('${entity.path}/lib'),
    ];

    final Set<String> found = <String>{};
    for (final Directory root in scanRoots) {
      for (final FileSystemEntity entity in root.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final String rel = entity.path
            .substring(repoRoot.path.length + 1)
            .replaceAll(r'\', '/');
        final String code = maskComments(entity.readAsStringSync());
        if (_legacySha256Pattern.hasMatch(code)) {
          found.add(rel);
        }
      }
    }

    final List<String> unexpected =
        found.difference(_kAllowedLegacySha256Sites).toList()..sort();
    expect(
      unexpected,
      isEmpty,
      reason:
          '以下文件新增了 Dart sha256.bind / sha256.startChunkedConversion；'
          '请改用 package:fushi_compute 的 ffcSha256File / ffcSha256FileSync / '
          'FfcSha256Hasher（#5591）：\n${unexpected.join('\n')}',
    );

    final List<String> stale =
        _kAllowedLegacySha256Sites.difference(found).toList()..sort();
    expect(
      stale,
      isEmpty,
      reason:
          '以下白名单文件已不再使用旧写法，请从 _kAllowedLegacySha256Sites 移除：\n'
          '${stale.join('\n')}',
    );
  });
}
