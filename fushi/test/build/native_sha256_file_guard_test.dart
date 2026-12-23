// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**

// 守卫：大文件 SHA-256 统一走 `fushi_compute` 的原生实现
// （`ffcSha256File` / `ffcSha256FileSync` / `FfcSha256Hasher`），禁止新增
// `sha256.bind(...)` 或 `sha256.startChunkedConversion(...)`（#5591）。
//
// 仅保留确实尚未直接依赖 `fushi_compute` 的极少数例外；一旦迁移，请同步移出白名单。
import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_corpus.dart';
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
    final RegExp packageLib = RegExp(r'^\.\./packages/[^/]+/lib/');
    final Set<String> found = <String>{
      for (final SourceFile file in <SourceFile>[
        ...dartSourcesUnder('lib'),
        ...dartSourcesUnder(
          '../packages',
        ).where((SourceFile f) => packageLib.hasMatch(f.path)),
      ])
        if (_legacySha256Pattern.hasMatch(maskComments(file.text)))
          file.path.startsWith('../')
              ? file.path.substring(3)
              : 'fushi/${file.path}',
    };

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
