import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

import '../helpers/reader_source_corpus.dart';

/// 引擎 JS 搬成 `assets/reader_engine/*.js` 之后的装配契约（G2）。
void main() {
  final ReaderEngineManifest manifest = ReaderEngineAssets.manifest;
  final List<File> jsFiles =
      Directory(ReaderEngineAssets.directory)
          .listSync()
          .whereType<File>()
          .where((File f) => f.path.endsWith('.js'))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));

  test('清单与磁盘上的 .js 一一对应（多一个、少一个都红）', () {
    final Set<String> onDisk = jsFiles
        .map((File f) => f.uri.pathSegments.last.replaceAll('.js', ''))
        .toSet();
    expect(onDisk, manifest.allFiles.toSet());
  });

  test('pubspec 把引擎目录声明成 asset', () {
    final String pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('- ${ReaderEngineAssets.directory}/'));
  });

  test('JS 里引用的每个 K.<名> 都在 ReaderEngineConstants 里，且没有多余常量', () {
    final Set<String> referenced = <String>{};
    final RegExp ref = RegExp(r'\bK\.([A-Za-z_]\w*)');
    for (final File f in jsFiles) {
      for (final RegExpMatch m in ref.allMatches(f.readAsStringSync())) {
        referenced.add(m.group(1)!);
      }
    }
    expect(referenced, ReaderEngineConstants.values.keys.toSet());
  });

  test('每种 view mode 都能装配，且只带自己那份 mode 文件', () {
    for (final ReaderViewMode mode in ReaderViewMode.values) {
      final String bundle = ReaderEngineBundle.assemble(mode);
      for (final String name in manifest.modules) {
        expect(bundle, contains(ReaderEngineAssets.file(name)), reason: name);
      }
      for (final ReaderViewMode other in ReaderViewMode.values) {
        for (final String name in manifest.modes[other]!) {
          if (manifest.modes[mode]!.contains(name)) continue;
          expect(
            bundle.contains(ReaderEngineAssets.file(name)),
            isFalse,
            reason: '${mode.storedName} bundle carries $name.js',
          );
        }
      }
    }
  });

  test('清单里的每个引擎文件都在某个源码守卫语料里（守卫不漏读搬走的 JS）', () {
    final Set<String> homed = kReaderEngineJsHomes.values
        .expand((List<String> names) => names)
        .toSet();
    expect(manifest.allFiles.toSet().difference(homed), isEmpty);
  });

  test('清单缺某个 view mode 的模块表直接抛错', () {
    expect(
      () => ReaderEngineManifest.parse('{"modules":[],"modes":{},"entry":"x"}'),
      throwsStateError,
    );
  });
}
