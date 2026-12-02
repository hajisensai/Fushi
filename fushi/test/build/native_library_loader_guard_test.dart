import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// 守卫：第一方原生库（登记表 `native/crates.json` 里的 Rust crate 与 C/C++ 模块）的
/// `DynamicLibrary.open` / `DynamicLibrary.process` 只许出现在唯一的加载器
/// `packages/fushi_ffi_view/lib/src/native_library.dart` 里；各绑定包只写一个 `NativeLibrarySpec`。
///
/// 背景（审计 dart-native-loader-dup）：每接一个原生库就把上一个包的加载器整份复制再改名，复制之后
/// 语义分叉——有的抛错、有的返回 null、有的连异常一起吞，服务端另写一套还带当前目录候选（DLL 投毒面）。
///
/// 其余仍直接开库的文件只能是操作系统库 / 第三方库（kernel32、libc、pdfium、mpv……），列在
/// [_thirdPartyOrSystem]，只减不增；它们也不得写出任何登记过的产物文件名（第一方库不能借道这里）。
void main() {
  final String repo = p.normalize(p.absolute('..'));
  const String loader = 'packages/fushi_ffi_view/lib/src/native_library.dart';
  final RegExp opens = RegExp(r'\bDynamicLibrary\s*\.\s*(?:open|process)\s*\(');

  final Map<String, String> sources = <String, String>{};
  final List<Directory> roots = <Directory>[
    Directory(p.join(repo, 'fushi', 'lib')),
    for (final Directory pkg in Directory(
      p.join(repo, 'packages'),
    ).listSync().whereType<Directory>())
      for (final String sub in const <String>['lib', 'bin'])
        Directory(p.join(pkg.path, sub)),
  ];
  for (final Directory root in roots) {
    if (!root.existsSync()) continue;
    for (final File f in root.listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      sources[p.relative(f.path, from: repo).replaceAll(r'\', '/')] = f
          .readAsStringSync();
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

  test('第一方库只经唯一加载器打开', () {
    expect(sources[loader], isNotNull, reason: '找不到加载器 $loader');
    expect(opens.hasMatch(sources[loader]!), isTrue);
    final List<String> fresh = <String>[
      for (final MapEntry<String, String> e in sources.entries)
        if (e.key != loader &&
            opens.hasMatch(e.value) &&
            !_thirdPartyOrSystem.contains(e.key))
          e.key,
    ];
    expect(
      fresh,
      isEmpty,
      reason:
          '这些文件直接开库：第一方库写一个 NativeLibrarySpec 经 NativeLibraryLoader 加载；'
          '确实是系统 / 第三方库才进 _thirdPartyOrSystem（先过拍板台）',
    );
  });

  test('直接开库的系统 / 第三方库清单只减不增，且不借道加载第一方库', () {
    for (final String file in _thirdPartyOrSystem) {
      final String? src = sources[file];
      expect(src, isNotNull, reason: '$file 已不存在：从清单里删掉');
      expect(opens.hasMatch(src!), isTrue, reason: '$file 已不再直接开库：从清单里删掉');
      // 相邻字面量拼接（`'fushi_' 'compute.dll'`、`'fushi_' + 'compute.dll'`）先并成一个再比，免得
      // 拆开写就绕过。
      final String joined = src.replaceAll(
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

/// 仍直接 `DynamicLibrary.open/process` 的系统库 / 第三方库调用点。只减不增。
const Set<String> _thirdPartyOrSystem = <String>{
  'fushi/lib/src/asr_host/asr_memory_gate.dart',
  'fushi/lib/src/diagnostics/native_heap_probe.dart',
  'fushi/lib/src/diagnostics/process_cpu_time.dart',
  'fushi/lib/src/diagnostics/thread_cpu_sampler.dart',
  'fushi/lib/src/diagnostics/windows_memory_probe.dart',
  'fushi/lib/src/lookup/selection_capture_ffi.dart',
  'fushi/lib/src/media/video/metadata/video_scrape_cleanup_service.dart',
  'fushi/lib/src/media/video/windows_hwdec_capability.dart',
  'fushi/lib/src/mining/gal_hook_tick_clock.dart',
  'fushi/lib/src/mining/galgame_japanese_locale.dart',
  'fushi/lib/src/mining/galgame_play_tracker.dart',
  'fushi/lib/src/mining/magpie_upscaling_service.dart',
  'fushi/lib/src/mining/tyrano_dom/tyrano_dom_attach_probe.dart',
  'fushi/lib/src/mining/web_mine_idle.dart',
  'fushi/lib/src/pdf/pdf_engine.dart',
  'fushi/lib/src/platform/ios/ios_device_family.dart',
  'fushi/lib/src/platform/windows_process_exit.dart',
  'fushi/lib/src/shortcuts/platform_modifier_state.dart',
  'fushi/lib/src/sync/desktop_foreground_guard.dart',
  'fushi/lib/src/utils/misc/child_process_containment.dart',
  'fushi/lib/src/utils/misc/updaters/windows_updater.dart',
  'packages/fushi_anki/lib/src/ankiconnect/anki_desktop_foreground.dart',
  'packages/fushi_core/lib/src/utils/process_directory_lock.dart',
  'packages/fushi_core/lib/src/utils/process_start_stamp.dart',
  'packages/fushi_engine/lib/media/audio_cd/windows_audio_cd_drive.dart',
  'packages/fushi_engine/lib/media/torrent/torrent_memory.dart',
  'packages/fushi_engine/lib/platform/desktop/windows_process_query.dart',
  'packages/fushi_engine/lib/platform/file_hard_link.dart',
  'packages/fushi_engine/lib/platform/media_disk_identity.dart',
  'packages/fushi_engine/lib/platform/windows_posix_rename.dart',
  'packages/fushi_server/lib/src/json_stdout_isolation.dart',
};
