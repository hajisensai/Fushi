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
/// - 状态码不靠「模块名叫 status」才被看见：Rust 侧 `native/*/src` 里任何 `const X: i32 = -N` 都必须定义在
///   `pub mod status` 里（落在本 crate 号段内），Dart 侧 `packages/*/lib`、`fushi/lib` 里任何
///   `static const int x = -N` 都必须是 `FfiStatus` 的项；不是返回码的负数哨兵与还没并进来的旧码只许出现在
///   下面两份白名单里，白名单只减不增（审计 rust-ffi-core-crate 复审：compute 的 `-20` 一码四义）。
void main() {
  final String repo = p.normalize(p.absolute('..'));
  String read(String rel) => File(p.join(repo, rel)).readAsStringSync();

  final RegExp rustConst = RegExp(r'pub const ([A-Z_0-9]+): i32 = (-?\d+);');
  final RegExp anyRustNegative = RegExp(
    r'\bconst ([A-Z_0-9]+)\s*:\s*i32\s*=\s*-\s*(?:\d|0x)',
  );
  final RegExp anyDartNegative = RegExp(
    r'static\s+const\s+int\s+(\w+)\s*=\s*-\s*(?:\d|0x)',
  );

  /// 不是返回码的负数常量（哨兵 / 输入取值），与还没并进号段的旧返回码（各带 BUG 号）。只减不增。
  const Map<String, String> rustAllowlist = <String, String>{
    'native/fushi_compute/src/pano.rs:TARGET_PAGE': '批次表里的页号哨兵，不是返回码',
    'native/fushi_rwkv/src/lib.rs:FRWKV_PRECISION_DEFAULT':
        '精度参数的「用默认」取值，不是返回码',
    'native/fushi_fsrs/src/store/ffi.rs:STORE_ERROR': 'BUG-5680',
    'native/fushi_fsrs/src/store/ffi.rs:STORE_BAD_ARGUMENT': 'BUG-5680',
    'native/fushi_fsrs/src/store/ffi.rs:STORE_NO_SPACE': 'BUG-5680',
    'native/fushi_fsrs/src/store/ffi.rs:STORE_NOT_MIGRATED': 'BUG-5680',
    'native/fushi_fsrs/src/store/ffi.rs:STORE_MIGRATING': 'BUG-5680',
    'native/fushi_fsrs/src/store/ffi.rs:STORE_LEGACY_UNMIGRATED': 'BUG-5680',
    'native/fushi_fsrs/src/store/ffi.rs:STORE_PANIC': 'BUG-5680',
    'native/fushi_web_core/src/adblock/mod.rs:CHECK_ERROR': 'BUG-5681',
  };
  const Map<String, String> dartAllowlist = <String, String>{
    'packages/fushi_compute/lib/src/pano/fushi_compute_pano.dart:targetPage':
        '页号哨兵（对应 Rust TARGET_PAGE）',
    'packages/fushi_core/lib/src/utils/process_directory_lock.dart:_invalidHandle':
        'Win32 INVALID_HANDLE_VALUE',
    'packages/fushi_engine/lib/media/torrent/anime_download_config.dart:activeLimitUnlimited':
        '配置取值：不限',
    'packages/fushi_engine/lib/media/torrent/anti_leech.dart:_permanentBan':
        '封禁时长哨兵',
    'packages/fushi_engine/lib/platform/desktop/windows_process_query.dart:_invalidHandleValue':
        'Win32 INVALID_HANDLE_VALUE',
    'packages/fushi_srs/lib/src/store/srs_core.dart:statusCode':
        'BUG-5680（STORE_*）',
    'packages/fushi_srs/lib/src/store/srs_core.dart:_noneI64': 'i64 的「无」哨兵',
    'fushi/lib/src/media/manga/reader/manga_read_aloud_controller.dart:_kLastOfPage':
        '页内位置哨兵',
    'fushi/lib/src/media/video/video_asbplayer_config.dart:kDoubleTapSubtitle':
        '配置取值',
    'fushi/lib/src/mining/advanced_mining/advanced_mining_controller.dart:kWordAudioOmitted':
        '取值哨兵',
    'fushi/lib/src/mining/galgame_play_tracker.dart:_invalidHandleValue':
        'Win32 INVALID_HANDLE_VALUE',
    'fushi/lib/src/models/preferences_repository.dart:floatingLyricColorFollowTheme':
        '偏好取值：跟随主题',
  };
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

  test('Rust：负数 i32 常量只在 status 模块里（白名单除外，只减不增）', () {
    final List<String> stray = <String>[];
    final Set<String> seen = <String>{};
    for (final Directory dir in Directory(
      p.join(repo, 'native'),
    ).listSync().whereType<Directory>()) {
      final Directory src = Directory(p.join(dir.path, 'src'));
      if (!src.existsSync()) continue;
      for (final File f in src.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.rs')) continue;
        final String rel = p.relative(f.path, from: repo).replaceAll(r'\', '/');
        String text = f.readAsStringSync();
        // status 模块里的常量由上面两条测试核对；先挖掉，剩下的都不该是负数 i32。
        for (
          String? m = module(text, 'status');
          m != null;
          m = module(text, 'status')
        ) {
          text = text.replaceFirst(m, '');
        }
        for (final RegExpMatch m in anyRustNegative.allMatches(text)) {
          final String key = '$rel:${m[1]}';
          if (rustAllowlist.containsKey(key)) {
            seen.add(key);
          } else {
            stray.add(key);
          }
        }
      }
    }
    expect(
      stray,
      isEmpty,
      reason:
          '负数 i32 常量要么是返回码（挪进本 crate 的 `pub mod status`、取自己号段，Dart 并进 FfiStatus），'
          '要么不是返回码（确实是哨兵时登记进 rustAllowlist 并写明）',
    );
    expect(
      rustAllowlist.keys.toSet().difference(seen),
      isEmpty,
      reason: '白名单里的项已经不存在了，删掉（只减不增）',
    );
  });

  test('Dart：负数 static const int 只在 FfiStatus 里（白名单除外，只减不增）', () {
    final List<String> stray = <String>[];
    final Set<String> seen = <String>{};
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
        if (!f.path.endsWith('.dart') || f.path.endsWith('.g.dart')) continue;
        final String rel = p.relative(f.path, from: repo).replaceAll(r'\', '/');
        if (rel == 'packages/fushi_ffi_view/lib/src/native_call.dart') continue;
        for (final RegExpMatch m in anyDartNegative.allMatches(
          f.readAsStringSync(),
        )) {
          final String key = '$rel:${m[1]}';
          if (dartAllowlist.containsKey(key)) {
            seen.add(key);
          } else {
            stray.add(key);
          }
        }
      }
    }
    expect(
      stray,
      isEmpty,
      reason:
          '原生返回码统一用 FfiStatus（专属码加 crate 前缀）；确实不是返回码的哨兵登记进 dartAllowlist 并写明',
    );
    expect(
      dartAllowlist.keys.toSet().difference(seen),
      isEmpty,
      reason: '白名单里的项已经不存在了，删掉（只减不增）',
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
