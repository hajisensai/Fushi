import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// 守卫：原生返回码全库只有一套。
///
/// - Rust 侧公共段只在 `native/fushi_ffi_core/src/lib.rs` 的 `status` 模块定义；各 crate 的 `status`
///   模块要么整个 `pub use fushi_ffi_core::status`，要么 `pub use fushi_ffi_core::status::*` 之后只加
///   落在自己号段（`ranges`）里的专属码，不再「同一个 -4 在两个库里是两回事」（审计 rust-ffi-core-crate）。
/// - Dart 侧只有 `packages/fushi_ffi_view/lib/src/native_call.dart` 的 `FfiStatus` 一份，逐项与 Rust 对齐：
///   公共码同名（`NULL_ARGUMENT` ↔ `nullArgument`），专属码带 crate 前缀（fushi_music 的 `NOT_FOUND` ↔
///   `musicNotFound`）。
void main() {
  final String repo = p.normalize(p.absolute('..'));
  String read(String rel) => File(p.join(repo, rel)).readAsStringSync();

  final RegExp rustConst = RegExp(r'pub const ([A-Z_]+): i32 = (-?\d+);');
  final RegExp dartConst = RegExp(r'static const int (\w+) = (-?\d+);');

  String camel(String screaming) {
    final List<String> parts = screaming.toLowerCase().split('_');
    return parts.first +
        parts
            .skip(1)
            .map((String w) => w[0].toUpperCase() + w.substring(1))
            .join();
  }

  /// `pub mod <name> { ... }` 的正文（花括号配平）。
  String? module(String src, String name) {
    final int start = src.indexOf('pub mod $name {');
    if (start < 0) return null;
    int depth = 0;
    for (int i = src.indexOf('{', start); i < src.length; i++) {
      if (src[i] == '{') depth++;
      if (src[i] == '}' && --depth == 0) return src.substring(start, i + 1);
    }
    return null;
  }

  final String core = read('native/fushi_ffi_core/src/lib.rs');
  final Map<String, int> common = <String, int>{
    for (final RegExpMatch m in rustConst.allMatches(module(core, 'status')!))
      m[1]!: int.parse(m[2]!),
  };
  final Map<String, (int, int)> ranges = <String, (int, int)>{
    for (final RegExpMatch m in RegExp(
      r'pub const ([A-Z_]+): \(i32, i32\) = \((-?\d+), (-?\d+)\);',
    ).allMatches(module(core, 'ranges')!))
      m[1]!.toLowerCase(): (int.parse(m[2]!), int.parse(m[3]!)),
  };
  final Map<String, int> dart = <String, int>{
    for (final RegExpMatch m in dartConst.allMatches(
      read('packages/fushi_ffi_view/lib/src/native_call.dart'),
    ))
      m[1]!: int.parse(m[2]!),
  };

  test('公共段：Rust 与 Dart FfiStatus 逐项一致', () {
    expect(common, isNotEmpty);
    for (final MapEntry<String, int> e in common.entries) {
      expect(dart[camel(e.key)], e.value, reason: 'FfiStatus.${camel(e.key)}');
    }
  });

  test('各 crate 的 status 模块只复用公共段，专属码在自己号段里且 Dart 有对应项', () {
    final Set<String> expectedDart = <String>{
      for (final String k in common.keys) camel(k),
    };
    for (final Directory dir in Directory(
      p.join(repo, 'native'),
    ).listSync().whereType<Directory>()) {
      final String crate = p.basename(dir.path);
      if (crate == 'fushi_ffi_core') continue;
      final Directory src = Directory(p.join(dir.path, 'src'));
      if (!src.existsSync()) continue;
      for (final File f in src.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.rs')) continue;
        final String? status = module(f.readAsStringSync(), 'status');
        if (status == null) continue;
        final String rel = p.relative(f.path, from: repo);
        expect(
          status,
          contains('pub use fushi_ffi_core::status::*;'),
          reason:
              '$rel：status 模块先 `pub use fushi_ffi_core::status::*;`，或整个换成 '
              '`pub use fushi_ffi_core::status;`',
        );
        final String short = crate.replaceFirst('fushi_', '');
        for (final RegExpMatch m in rustConst.allMatches(status)) {
          final int code = int.parse(m[2]!);
          final (int, int)? range = ranges[short];
          expect(
            range,
            isNotNull,
            reason: '$rel：$crate 有专属码，先在 fushi_ffi_core::ranges 领号段',
          );
          expect(
            code >= range!.$1 && code <= range.$2,
            isTrue,
            reason: '$rel：${m[1]} = $code 不在 $crate 的号段 $range 里',
          );
          final String name = short + camel(m[1]!).replaceRange(0, 1, m[1]![0]);
          expect(dart[name], code, reason: 'FfiStatus.$name 缺失或与 $rel 不符');
          expectedDart.add(name);
        }
      }
    }
    expect(
      dart.keys.toSet(),
      expectedDart,
      reason: 'FfiStatus 的项要么是公共码，要么对应某个 crate 的专属码（多出来的删掉）',
    );
  });

  test('Dart 侧没有别的返回码镜像', () {
    final List<String> mirrors = <String>[];
    final RegExp mirror = RegExp(
      r'abstract final class \w*Status\s*\{[^}]*static const int ok = 0;',
    );
    for (final String root in <String>['packages', 'fushi/lib']) {
      for (final File f in Directory(
        p.join(repo, root),
      ).listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart')) continue;
        final String rel = p.relative(f.path, from: repo).replaceAll(r'\', '/');
        if (rel == 'packages/fushi_ffi_view/lib/src/native_call.dart') continue;
        if (mirror.hasMatch(f.readAsStringSync())) mirrors.add(rel);
      }
    }
    expect(
      mirrors,
      isEmpty,
      reason: '返回码统一用 package:fushi_ffi_view/native_call.dart 的 FfiStatus',
    );
  });
}
