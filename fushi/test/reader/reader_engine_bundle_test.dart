// tests-for-changes: fushi/integration_test/**
// tests-for-changes: fushi/test/**
// tests-for-changes: fushi/test_driver/**
// tests-for-changes: fushi/tool/**
// tests-for-changes: fushi/assets/reader_engine/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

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

  // BUG-5661：守卫直接读引擎文件（readerEngineFile / readReaderSources），不再经「搬家前
  // 住在哪个 Dart 文件」的别名表。这里禁止测试 / 工具里再出现指向已不存在的
  // lib/src/reader/*_script(s).dart 的路径字面量——照抄旧路径的新守卫会读不到 JS、
  // 负向断言真空通过。引擎搬家时一并删掉的压缩器、别名语料及其测试也在此列：注释里
  // 「去看 X 守着」指向不存在的文件，读者就会以为那条约束还有人守。
  test('tests and tools never name a deleted reader engine path', () {
    final RegExp scriptPath = RegExp(
      r'''lib/src/reader/[a-z0-9_]+_scripts?\.dart'''
      r'''|lib/src/reader/reader_script_compactor\.dart'''
      r'''|test/reader/reader_script_compactor_test\.dart'''
      r'''|test/helpers/reader_source_corpus\.dart''',
    );
    final List<String> offenders = <String>[];
    for (final String root in <String>[
      'test',
      'integration_test',
      'test_driver',
      'tool',
    ]) {
      final Directory dir = Directory(root);
      if (!dir.existsSync()) continue;
      for (final FileSystemEntity e in dir.listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        final String text = e.readAsStringSync();
        for (final RegExpMatch m in scriptPath.allMatches(text)) {
          if (!File(m.group(0)!).existsSync()) {
            offenders.add('${e.path}: ${m.group(0)}');
          }
        }
      }
    }
    expect(offenders, isEmpty);
  });

  test('清单缺某个 view mode 的模块表直接抛错', () {
    expect(
      () => ReaderEngineManifest.parse('{"modules":[],"modes":{},"entry":"x"}'),
      throwsStateError,
    );
  });
}
