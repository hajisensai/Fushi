// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/bin/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/dynamic_library_open_scan.dart';
import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';

/// 守卫：第一方原生库（登记表 `native/crates.json` 里的 Rust crate 与 C/C++ 模块）的
/// `DynamicLibrary.open` / `DynamicLibrary.process` 只许出现在唯一的加载器
/// `packages/fushi_ffi_view/lib/src/native_library.dart` 里；各绑定包只写一个 `NativeLibrarySpec`。
///
/// 背景（审计 dart-native-loader-dup）：每接一个原生库就把上一个包的加载器整份复制再改名，复制之后
/// 语义分叉——有的抛错、有的返回 null、有的连异常一起吞，服务端另写一套还带当前目录候选（DLL 投毒面）。
///
/// 加载器以外的调用点按 AST 判（`test/helpers/dynamic_library_open_scan.dart`），判据跟着
/// **开的是什么库**走，不跟着文件走——把一处 `open('user32.dll')` 从一个文件搬到另一个文件是合法
/// 重构，守卫不该因此红（2026-12 `platform_updater.dart` 拆出 `updaters/windows_updater.dart` 时
/// 按文件登记的旧版就这么红过）：
/// * 实参是字符串字面量：库名必须在 [_systemLibraries]（操作系统库，只减不增），且不是任何登记过的
///   第一方产物名——哪个文件写都行；
/// * 实参是算出来的、或 `DynamicLibrary.process()`（进程符号表，iOS 上第一方库也静态链在这里）：
///   源码里看不出开的是谁，文件必须在 [_computedOrProcess]（只减不增），且不得写出任何登记过的
///   产物文件名（第一方库不能借道这里）。
void main() {
  final String repo = p.normalize(p.absolute('..'));
  const String loader = 'packages/fushi_ffi_view/lib/src/native_library.dart';

  final Map<String, List<DynamicLibraryOpen>> opens =
      <String, List<DynamicLibraryOpen>>{};
  final Map<String, String> sources = <String, String>{};
  int scanned = 0;
  void scanOne(String rel, String src) {
    scanned++;
    // 先按文本粗筛（几千个文件逐个解析 AST 太慢），提到 DynamicLibrary 的再按 AST 判。
    if (!src.contains('DynamicLibrary')) return;
    final List<DynamicLibraryOpen> found = dynamicLibraryOpens(src);
    if (found.isEmpty) return;
    opens[rel] = found;
    sources[rel] = src;
  }

  // app 的 lib 与各包的 lib 走共享语料（路径相对仓库根；生成文件不看）。
  for (final SourceFile f in productDartSources()) {
    scanOne(
      f.path.startsWith('../')
          ? f.path.substring('../'.length)
          : 'fushi/${f.path}',
      f.text,
    );
  }
  // 各包的 bin/ 不在共享语料的根里（语料只收 lib），照旧自己列。
  for (final Directory pkg in Directory(
    p.join(repo, 'packages'),
  ).listSync().whereType<Directory>()) {
    final Directory bin = Directory(p.join(pkg.path, 'bin'));
    if (!bin.existsSync()) continue;
    for (final File f in bin.listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      scanOne(
        p.relative(f.path, from: repo).replaceAll(r'\', '/'),
        f.readAsStringSync(),
      );
    }
  }

  final Set<String> artifacts = <String>{};
  final Map<String, Object?> registry =
      jsonDecode(File(p.join(repo, 'native', 'crates.json')).readAsStringSync())
          as Map<String, Object?>;
  for (final Object? raw in registry['crates']! as List<Object?>) {
    final Map<String, Object?> crate = raw! as Map<String, Object?>;
    for (final Object? e
        in ((crate['platforms'] as Map<String, Object?>?) ??
                <String, Object?>{})
            .values) {
      final Object? artifact = (e! as Map<String, Object?>)['artifact'];
      if (artifact is String && !artifact.contains(' ')) {
        artifacts.add(artifact);
      }
    }
  }

  test('前置：扫描面与调用点都没塌（守卫没跑空）', () {
    expect(scanned, greaterThan(3000), reason: '只扫到 $scanned 个 .dart 文件');
    expect(opens[loader], isNotNull, reason: '找不到加载器 $loader 里的开库调用');
    final int calls = opens.values.fold(
      0,
      (int n, List<DynamicLibraryOpen> l) => n + l.length,
    );
    expect(calls, greaterThanOrEqualTo(60), reason: '只认出 $calls 处开库调用');
    expect(artifacts.length, greaterThanOrEqualTo(20));
  });

  test('第一方库只经唯一加载器打开', () {
    final List<String> offenders = <String>[
      for (final MapEntry<String, List<DynamicLibraryOpen>> e in opens.entries)
        if (e.key != loader)
          for (final DynamicLibraryOpen o in e.value)
            if (o.kind == DynamicLibraryOpenKind.named
                ? !_systemLibraries.contains(o.name)
                : !_computedOrProcess.contains(e.key))
              '${e.key}:$o',
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          '这些调用点直接开库：第一方库写一个 NativeLibrarySpec 经 NativeLibraryLoader 加载；'
          '确实是操作系统库才进 _systemLibraries，算出来的路径 / process() 才进 '
          '_computedOrProcess（先过拍板台）：\n${offenders.join('\n')}',
    );
  });

  test('系统库名与第一方产物名不相交，且每个都还有人开（只减不增）', () {
    final Set<String> lowerArtifacts = <String>{
      for (final String a in artifacts) a.toLowerCase(),
    };
    final Set<String> opened = <String>{
      for (final List<DynamicLibraryOpen> l in opens.values)
        for (final DynamicLibraryOpen o in l)
          if (o.name case final String name) name,
    };
    for (final String name in _systemLibraries) {
      expect(
        lowerArtifacts.contains(name.toLowerCase()) ||
            name.toLowerCase().contains('fushi'),
        isFalse,
        reason: '$name 是第一方库：改走 NativeLibrarySpec',
      );
      expect(opened, contains(name), reason: '已没有人开 $name：从清单里删掉');
    }
  });

  test('算出来的路径 / process() 清单只减不增，且不借道加载第一方库', () {
    for (final String file in _computedOrProcess) {
      final List<DynamicLibraryOpen>? found = opens[file];
      expect(
        found != null &&
            found.any(
              (DynamicLibraryOpen o) => o.kind != DynamicLibraryOpenKind.named,
            ),
        isTrue,
        reason: '$file 已没有算出来的 open / process()：从清单里删掉',
      );
      // 相邻字面量拼接（`'fushi_' 'compute.dll'`、`'fushi_' + 'compute.dll'`）先并成一个再比，免得
      // 拆开写就绕过。
      final String joined = sources[file]!.replaceAll(
        RegExp(r'''(['"])\s*\+?\s*\1'''),
        '',
      );
      for (final String artifact in artifacts) {
        expect(
          joined.contains("'$artifact'") || joined.contains('"$artifact"'),
          isFalse,
          reason: '$file 写着第一方产物名 $artifact：改走 NativeLibrarySpec',
        );
      }
    }
  });
}

/// 加载器以外可以按字面量直接开的操作系统库。只减不增；新增先过拍板台。
const Set<String> _systemLibraries = <String>{
  'advapi32.dll',
  // DPAPI：读写 flutter_secure_storage 的落盘文件（BUG-6372）。
  'crypt32.dll',
  'dxgi.dll',
  'iphlpapi.dll',
  'kernel32.dll',
  'libc.so',
  // 两份 C 运行库各有自己的环境变量副本，NO_PROXY 要从两份里都移走（BUG-7037）。
  'msvcrt.dll',
  'ntdll.dll',
  'rstrtmgr.dll',
  'ucrtbase.dll',
  'user32.dll',
};

/// 加载器以外 `DynamicLibrary.open(<算出来的路径>)` / `DynamicLibrary.process()` 的文件。只减不增。
const Set<String> _computedOrProcess = <String>{
  'fushi/lib/src/asr_host/asr_memory_gate.dart',
  'fushi/lib/src/diagnostics/native_heap_probe.dart',
  'fushi/lib/src/diagnostics/process_cpu_time.dart',
  'fushi/lib/src/diagnostics/thread_cpu_sampler.dart',
  'fushi/lib/src/media/video/metadata/video_scrape_cleanup_service.dart',
  'fushi/lib/src/pdf/pdf_engine.dart',
  'fushi/lib/src/platform/ios/ios_device_family.dart',
  // 系统 libc 只在这里取（锁、落盘、硬链接共用）。
  'packages/fushi_core/lib/platform/posix_libc.dart',
  'packages/fushi_core/lib/src/utils/process_start_stamp.dart',
  'packages/fushi_engine/lib/media/torrent/torrent_memory.dart',
  'packages/fushi_server/lib/src/json_stdout_isolation.dart',
};
