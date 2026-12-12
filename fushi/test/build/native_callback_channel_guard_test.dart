// tests-for-changes: fushi/lib/**
// tests-for-changes: native/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_mask.dart';

/// 守卫：原生线程回调 Dart 只有一条通道——`Dart_PostCObject` 往 Dart 端口发消息。
///
/// - Rust 侧：`Dart_CObject` / `Dart_PostCObject` 的 C 表示只在 `native/fushi_ffi_core/src/dart_port.rs`
///   定义一份，各 crate 经 `fushi_ffi_core::dart_port` 用它，不再各抄一份（审计 ffi-async-per-call-isolate）；
/// - Dart 侧：第一方代码不建 `NativeCallable` / `Pointer.fromFunction` 回调（BUG-5413：listener 的
///   函数指针随 isolate 销毁，进程级原生线程再调就 abort），`NativeApi.postCObject` 只在
///   `packages/fushi_ffi_view/lib/src/native_event_port.dart` 交给原生库（与 `native_call.dart` 并列，
///   任何长驻、带回调的原生库都从这里取，不反向依赖某个绑定包）。
///
/// 系统 API 的同步回调（如 Win32 `EnumWindows`，回调在调用返回前跑完）列在 [_syncSystemCallbacks]，只减不增。
void main() {
  final String repo = p.normalize(p.absolute('..'));
  const String rustChannel = 'native/fushi_ffi_core/src/dart_port.rs';
  const String dartChannel =
      'packages/fushi_ffi_view/lib/src/native_event_port.dart';

  // Rust 与 Dart 的注释语法相同（`//`、可嵌套的 `/* */`），共用 maskComments。它按 Dart 词法认字符串：
  // Rust 的生命周期 `'a` 会被当成单引号串直到行尾——串内容不掩，只会让那一行的行尾注释留下，
  // 判定只会更严，不会把真定义掩掉。
  String strip(String text) => maskComments(text);

  Map<String, String> collect(List<String> roots, String ext) {
    final Map<String, String> out = <String, String>{};
    for (final String root in roots) {
      final Directory dir = Directory(p.join(repo, root));
      if (!dir.existsSync()) continue;
      for (final File f in dir.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith(ext)) continue;
        final String rel = p.relative(f.path, from: repo).replaceAll(r'\', '/');
        if (rel.contains('/target/')) continue;
        out[rel] = strip(f.readAsStringSync());
      }
    }
    return out;
  }

  test('Rust：Dart_CObject / Dart_PostCObject 只在 fushi_ffi_core 定义一份', () {
    final Map<String, String> rust = collect(<String>['native'], '.rs');
    expect(rust[rustChannel], isNotNull, reason: '找不到 $rustChannel');
    final RegExp defines = RegExp(
      r'\b(?:struct|type)\s+(?:DartCObject|Dart_CObject|PostCObjectFn)\b'
      r'|\bextern\s+"C"\s+fn\s*\(\s*\w+\s*:\s*i64\s*,\s*\w+\s*:\s*\*mut\b',
    );
    final List<String> copies = <String>[
      for (final MapEntry<String, String> e in rust.entries)
        if (e.key != rustChannel && defines.hasMatch(e.value)) e.key,
    ];
    expect(
      copies,
      isEmpty,
      reason: '这些文件自己定义了 Dart 端口消息的 C 表示：改用 fushi_ffi_core::dart_port',
    );
  });

  test('Dart：第一方代码不建跨 isolate 的原生回调，postCObject 只有一个出口', () {
    // app 的 lib 与各包的 lib 走共享语料（键：相对仓库根的路径；生成文件不看）。
    final Map<String, String> dart = <String, String>{
      for (final SourceFile f in productDartSources())
        (f.path.startsWith('../')
                ? f.path.substring('../'.length)
                : 'fushi/${f.path}'):
            f.masked,
    };
    final RegExp callback = RegExp(
      r'\bNativeCallable\s*(?:<[^>]*>)?\s*\.|\bPointer\s*\.\s*fromFunction\b',
    );
    final RegExp post = RegExp(r'\bNativeApi\s*\.\s*postCObject\b');
    final List<String> callbacks = <String>[
      for (final MapEntry<String, String> e in dart.entries)
        if (callback.hasMatch(e.value) && !_syncSystemCallbacks.contains(e.key))
          e.key,
    ];
    expect(
      callbacks,
      isEmpty,
      reason:
          '这些文件建了 NativeCallable / Pointer.fromFunction 回调：原生线程回调 Dart 一律走 '
          'fushi_ffi_core::dart_port（Dart 侧 NativeEventPort）',
    );
    final List<String> posts = <String>[
      for (final MapEntry<String, String> e in dart.entries)
        if (e.key != dartChannel && post.hasMatch(e.value)) e.key,
    ];
    expect(
      posts,
      isEmpty,
      reason: 'NativeApi.postCObject 只经 NativeEventPort 交出',
    );
    for (final String file in _syncSystemCallbacks) {
      expect(dart[file], isNotNull, reason: '$file 已不存在：从清单里删掉');
      expect(
        callback.hasMatch(dart[file]!),
        isTrue,
        reason: '$file 已不再建回调：从清单里删掉',
      );
    }
  });
}

/// 系统 API 的同步回调（回调在那次调用返回前跑完，不跨 isolate 生命周期）。只减不增。
const Set<String> _syncSystemCallbacks = <String>{};
