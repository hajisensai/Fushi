// tests-for-changes: **
// 守卫：归档类 vendored 文件（tool/vendored_binaries.py LINKED_SUFFIXES）在各检出里是机器缓存的硬链接，
// 原地写一个就改掉缓存和所有检出（BUG-6948 复核：pack_gradle_dep_cache.py 直接 open("wb")）。
// 所以每个提到这些文件或其目录的脚本都登记在这里：读它，还是换掉它；换掉的必须走
// vendored_binaries.replacing（写同目录临时文件再 os.replace）。新脚本提到了、没登记就红。
//
// 看不到的：只从参数里拿到路径、自己不写路径的脚本；工作流 YAML（CI 机器用完即弃）。
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

const String _reads = 'reads';
const String _replaces = 'replaces';

const Map<String, String> _known = <String, String>{
  // Names or paths only, for store keys and messages.
  '.github/actions/native-store-names/names.sh': _reads,
  'tool/cloud_units/guest_tools.sh': _reads,
  'tool/native_crates.py': _reads,
  // Unpack it into a build directory.
  'third_party/ffmpeg_kit_next_flutter/android/build.gradle': _reads,
  'third_party/media_kit_libs_ios_video/ios/Makefile': _reads,
  'third_party/media_kit_libs_macos_video/macos/Makefile': _reads,
  'third_party/media_kit_libs_windows_video/windows/CMakeLists.txt': _reads,
  'tool/bluray/build_libmpv.ps1': _reads,
  'tool/linux/build_bundle.sh': _reads,
  'tool/mihon/build_desktop_runtime.ps1': _reads,
  'tool/mihon/build_desktop_runtime.sh': _reads,
  // Make a file of that name in an output directory they are given.
  'tool/bluray/platforms/build_android.sh': _reads,
  'tool/ffmpeg-unified/mobile/build_android.sh': _reads,
  'tool/ffmpeg-unified/mobile/build_macos.sh': _reads,
  'tool/ffmpeg-unified/mobile/verify_mobile_outputs.py': _reads,
  'tool/mihon/pack_gradle_dep_cache.py': _replaces,
};

final RegExp _script = RegExp(
  r'(\.(py|sh|bash|ps1|psm1|bat|cmd|mjs|js|ts|rb|dart|cmake|gradle|kts|podspec)'
  r'|(^|/)(CMakeLists\.txt|Makefile|Dockerfile))$',
);
final RegExp _test = RegExp(r'(_test\.|\.test\.|(^|/)test_|(^|/)tests?/)');

/// Python that opens or writes a file at its own path (`fileobj=`: a stream).
final RegExp _inPlace = RegExp(
  r"""open\((?!fileobj=)[^)]*["'](?:[wax]b?\+?|r\+b?|rb\+)["']|\.write_(?:bytes|text)\(""",
);

void main() {
  test(
    'every script that names a shared archive is known, and none writes into one',
    () {
      final String tool = File(
        '../tool/vendored_binaries.py',
      ).readAsStringSync();
      final List<String> suffixes = <String>[
        for (final RegExpMatch m in RegExp(r'"(\.[\w.]+)"').allMatches(
          RegExp(r'LINKED_SUFFIXES[^=]*= \((.*?)\)').firstMatch(tool)![1]!,
        ))
          m[1]!,
      ];
      expect(suffixes, containsAll(<String>['.7z', '.tar.gz', '.jar']));
      final Map<String, dynamic> manifest =
          jsonDecode(File('../tool/vendored_binaries.json').readAsStringSync())
              as Map<String, dynamic>;
      final Set<String> names = <String>{
        'third_party/jogamp',
        'third_party/mihon_build',
      };
      for (final dynamic f in manifest['files'] as List<dynamic>) {
        final String path = (f as Map<String, dynamic>)['path'] as String;
        if (!suffixes.any(path.endsWith)) continue;
        final int slash = path.lastIndexOf('/');
        names
          ..add(path.substring(slash + 1))
          ..add(path.substring(0, slash));
      }
      expect(names.length, greaterThan(15));
      final RegExp named = RegExp(names.map(RegExp.escape).join('|'));

      final ProcessResult files = Process.runSync('git', <String>[
        'ls-files',
      ], workingDirectory: '..');
      expect(files.exitCode, 0);
      final Map<String, String> found = <String, String>{};
      for (final String f in const LineSplitter().convert('${files.stdout}')) {
        if (!_script.hasMatch(f) ||
            _test.hasMatch(f) ||
            f.startsWith('tool/vendored_binaries.')) {
          continue;
        }
        final File file = File('../$f');
        if (!file.existsSync()) continue;
        final String text = utf8
            .decode(file.readAsBytesSync(), allowMalformed: true)
            .replaceAll(r'\', '/');
        if (named.hasMatch(text)) found[f] = text;
      }
      expect(
        found.keys.toSet().difference(_known.keys.toSet()),
        isEmpty,
        reason:
            'names a file that is a hard link to every other checkout: see what '
            'it does to it, and add it to _known. One that makes a new version '
            'writes it through vendored_binaries.replacing',
      );
      expect(
        _known.keys.toSet().difference(found.keys.toSet()),
        isEmpty,
        reason: 'names none any more: remove it from _known',
      );
      for (final MapEntry<String, String> e in _known.entries) {
        if (e.value != _replaces) continue;
        final String text = found[e.key]!;
        expect(text, contains('vendored_binaries.replacing('), reason: e.key);
        expect(
          <String>[
            for (final RegExpMatch m in _inPlace.allMatches(text))
              if (!text
                  .substring(text.lastIndexOf('\n', m.start) + 1, m.start)
                  .contains('replacing('))
                m[0]!,
          ],
          isEmpty,
          reason: '${e.key} writes a file outside replacing()',
        );
      }
    },
  );
}
