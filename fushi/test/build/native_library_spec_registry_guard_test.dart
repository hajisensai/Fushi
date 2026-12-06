// tests-for-changes: .github/workflows/**
// tests-for-changes: fushi/lib/**
// tests-for-changes: native/*
// tests-for-changes: native/*/*
// tests-for-changes: native/*/src/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: tool/**
// tests-for-changes: native/*/*/*
// tests-for-changes: packages/*/*

import 'dart:convert';
import 'dart:io';

import 'package:fushi/src/media/video/bluray_aacs_module.dart'
    show kFushiAacsSpec;
import 'package:fushi_compute/fushi_compute.dart' show kFushiComputeSpec;
import 'package:fushi_corpus/fushi_corpus.dart' show kFushiCorpusSpec;
import 'package:fushi_dictionary/fushi_dictionary_core.dart'
    show kFushiDictsSpec;
import 'package:fushi_ffi_view/native_library.dart';
import 'package:fushi_music/fushi_music.dart' show kFushiMusicSpec;
import 'package:fushi_p2p/fushi_p2p.dart' show kFushiP2pSpec;
import 'package:fushi_rwkv/fushi_rwkv.dart' show kFushiRwkvSpec;
import 'package:fushi_srs/fushi_srs.dart' show kFushiFsrsSpec;
import 'package:fushi_torrent/fushi_torrent.dart'
    show kFushiTorrentSpec, kFushiTorrentSymbols;
import 'package:fushi_web_core/fushi_web_core.dart' show kFushiWebCoreSpec;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:analyzer/dart/ast/ast.dart' show Expression;

import '../helpers/dart_decl_ast.dart';

/// 守卫：第一方原生库的 Dart spec（[NativeLibrarySpec]，加载一律经 [NativeLibraryLoader]）与登记表
/// `native/crates.json` 逐项相等。登记表是名字、产物文件名、环境变量、ABI 握手符号、硬依赖与否的唯一
/// 真相源；Dart 运行时读不到它，只能把这些写成 `const`，这里保证两边不漂。
///
/// - 全集按源码扫：`lib/` 里每个 `NativeLibrarySpec(` / `NativeLibrarySpec.rust(` 声明的 `name:` 都得是
///   登记过的库，且登记表里每个带 Dart 绑定包的库都恰好有一个 spec——新库只写一个 spec，漏写 / 多写都红。
/// - 逐项比：[_specs] 是这些 spec 的常量本身（编译期引用，改名即编译失败）。
void main() {
  final String repo = p.normalize(p.absolute('..'));
  final Map<String, Object?> registry =
      jsonDecode(File(p.join(repo, 'native', 'crates.json')).readAsStringSync())
          as Map<String, Object?>;
  final Map<String, Map<String, Object?>> crates =
      <String, Map<String, Object?>>{
        for (final Object? raw in registry['crates']! as List<Object?>)
          (raw! as Map<String, Object?>)['name']! as String:
              raw as Map<String, Object?>,
      };

  const List<NativeLibrarySpec> specs = <NativeLibrarySpec>[
    kFushiComputeSpec,
    kFushiCorpusSpec,
    kFushiMusicSpec,
    kFushiRwkvSpec,
    kFushiFsrsSpec,
    kFushiP2pSpec,
    kFushiWebCoreSpec,
    kFushiDictsSpec,
    kFushiTorrentSpec,
    kFushiAacsSpec,
  ];

  test('源码里声明的 spec 正是这里比对的这一组，且覆盖登记表里每个带 Dart 绑定包的库', () {
    final Map<String, List<String>> declared = <String, List<String>>{};
    final List<Directory> roots = <Directory>[
      Directory(p.join(repo, 'fushi', 'lib')),
      for (final Directory pkg in Directory(
        p.join(repo, 'packages'),
      ).listSync().whereType<Directory>())
        Directory(p.join(pkg.path, 'lib')),
    ];
    for (final Directory root in roots) {
      if (!root.existsSync()) continue;
      for (final File f in root.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart')) continue;
        // 按语法树认 `NativeLibrarySpec(name: '…')` / `NativeLibrarySpec.rust(…)`：
        // 注释里的示例不算。
        for (final Expression spec in callsNamed(
          DartSource(f.readAsStringSync()).unit,
          'NativeLibrarySpec',
        )) {
          final Expression? name = namedArgumentOf(spec, 'name');
          if (name == null) continue;
          (declared[stringValue(name)] ??= <String>[]).add(
            p.relative(f.path, from: repo).replaceAll(r'\', '/'),
          );
        }
      }
    }
    for (final MapEntry<String, List<String>> e in declared.entries) {
      expect(
        e.value,
        hasLength(1),
        reason: '${e.key} 的 spec 声明了不止一次：${e.value}',
      );
      expect(
        crates.containsKey(e.key),
        isTrue,
        reason:
            '${e.value.single} 声明的 ${e.key} 不在 native/crates.json 里：先登记再写 spec',
      );
    }
    expect(
      declared.keys.toSet(),
      specs.map((NativeLibrarySpec s) => s.name).toSet(),
      reason: '新加的 spec 要加进本守卫的比对清单',
    );
    for (final MapEntry<String, Map<String, Object?>> c in crates.entries) {
      final String? pkg = c.value['dart_package'] as String?;
      if (pkg == null) continue;
      expect(
        declared[c.key],
        isNotNull,
        reason: '${c.key} 有 Dart 绑定包 $pkg，却没有 NativeLibrarySpec',
      );
      expect(
        declared[c.key]!.single,
        startsWith('$pkg/lib/'),
        reason: '${c.key} 的 spec 应写在它的绑定包 $pkg 里',
      );
    }
  });

  for (final NativeLibrarySpec spec in specs) {
    test('${spec.name}：spec 与登记表逐项相等', () {
      final Map<String, Object?> crate = crates[spec.name]!;
      final String prefix =
          (crate['env_prefix'] as String?) ?? spec.name.toUpperCase();
      expect(spec.envVar, '${prefix}_LIB', reason: '环境变量');
      expect(
        spec.abiSymbol,
        crate['abi_symbol'],
        reason: 'ABI 握手符号（登记表 abi_symbol）',
      );
      final Map<String, Object?> platforms =
          crate['platforms']! as Map<String, Object?>;
      bool allAlways = true;
      for (final MapEntry<String, Object?> e in platforms.entries) {
        final Map<String, Object?> entry = e.value! as Map<String, Object?>;
        if (entry['required'] != 'always') allAlways = false;
        if (e.key == 'ios') {
          expect(
            spec.iosLinked,
            isTrue,
            reason: 'iOS 由登记表经 ${entry['via']} 链入',
          );
          continue;
        }
        expect(
          spec.fileNameFor(e.key),
          entry['artifact'],
          reason: '${e.key} 的产物文件名',
        );
      }
      if (!platforms.containsKey('ios')) {
        // iOS 不经伞形库时由 Xcode 工程直接链进（fushidicts）或没有这个库（fushi_aacs）：spec 自己说明。
        expect(
          spec.iosLinked,
          spec.name == 'fushidicts',
          reason: 'iOS：登记表没列这个库',
        );
      }
      expect(
        spec.required,
        allAlways,
        reason:
            '硬依赖与否：登记表每个平台都是 required: always 才是硬依赖（只能 load），否则是可选库（tryLoad）',
      );
    });
  }

  test('Rust crate 的 ABI_VERSION 与 Dart spec 的 abiVersion 相等', () {
    final RegExp abi = RegExp(r'pub const ABI_VERSION: i32 = (\d+);');
    for (final NativeLibrarySpec spec in specs) {
      final Directory src = Directory(p.join(repo, 'native', spec.name, 'src'));
      if (!File(p.join(repo, 'native', spec.name, 'Cargo.toml')).existsSync()) {
        continue;
      }
      final List<int> versions = <int>[
        for (final File f in src.listSync(recursive: true).whereType<File>())
          if (f.path.endsWith('.rs'))
            for (final RegExpMatch m in abi.allMatches(f.readAsStringSync()))
              int.parse(m[1]!),
      ];
      if (spec.abiVersion == null) {
        expect(
          versions,
          isEmpty,
          reason: '${spec.name}：Rust 有 ABI_VERSION，spec 却不握手',
        );
        continue;
      }
      expect(
        versions,
        <int>[spec.abiVersion!],
        reason:
            '${spec.name}：Rust 的 ABI_VERSION 与 Dart spec 的 abiVersion 不一致'
            '（升 ABI 要两边一起改）',
      );
    }
  });

  test('构建脚本 / CI 的 ABI 冒烟从 lib.rs 读 ABI_VERSION，不写死数字', () {
    // 升 ABI 只改 lib.rs 一处：写死的 `assert v == 1` 会在升版后把构建判红（corpus 2 的 mac 构建脚本）。
    final RegExp hardCoded = RegExp(r'abi_version[^\n]*(?:==|!=|-eq|-ne)\s*\d');
    final List<File> scripts = <File>[
      for (final Directory crate in Directory(
        p.join(repo, 'native'),
      ).listSync().whereType<Directory>())
        for (final File f in crate.listSync().whereType<File>())
          if (f.path.endsWith('.sh') || f.path.endsWith('.ps1')) f,
      for (final File f in Directory(
        p.join(repo, 'tool'),
      ).listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.sh') || f.path.endsWith('.ps1')) f,
      for (final File f in Directory(
        p.join(repo, '.github', 'workflows'),
      ).listSync().whereType<File>())
        if (f.path.endsWith('.yml')) f,
    ];
    final List<String> stray = <String>[
      for (final File f in scripts)
        for (final (int i, String line) in f.readAsLinesSync().indexed)
          if (hardCoded.hasMatch(line))
            '${p.relative(f.path, from: repo).replaceAll(r'\', '/')}:${i + 1}',
    ];
    expect(
      scripts.map((File f) => p.basename(f.path)),
      contains('build_macos_dylib.sh'),
    );
    expect(
      stray,
      isEmpty,
      reason:
          '用 `sed -n "s/^pub const ABI_VERSION: i32 = \\([0-9]*\\);.*/\\1/p" src/lib.rs` 读出来再比',
    );
  });

  test('没有 ABI 握手的库必须在加载时查齐符号（check 或 commonSymbols）', () {
    for (final NativeLibrarySpec spec in specs) {
      if (spec.abiSymbol != null) continue;
      expect(
        spec.check != null || spec.commonSymbols.isNotEmpty,
        isTrue,
        reason:
            '${spec.name}：没有 abiSymbol 时，库比绑定旧只能靠加载期查符号发现；给 spec 加 `check:`'
            '（构造整张绑定表）或 `commonSymbols:`，否则缺符号会以裸 ArgumentError 在调用处崩',
      );
    }
  });

  test('fushi_torrent 的 commonSymbols 与 ffigen 绑定里 lookup 的符号逐项相等', () {
    final String bindings = File(
      p.join(
        repo,
        'packages/fushi_torrent/lib/src/ffi/fushi_torrent_bindings.dart',
      ),
    ).readAsStringSync();
    final Set<String> looked = <String>{
      for (final RegExpMatch m in RegExp(
        r"'(ht_[a-z0-9_]+)'",
      ).allMatches(bindings))
        m[1]!,
    };
    expect(looked, isNotEmpty);
    expect(kFushiTorrentSymbols.toSet(), looked);
    expect(kFushiTorrentSpec.commonSymbols, same(kFushiTorrentSymbols));
  });
}
