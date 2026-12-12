import 'dart:io';

import 'package:test/test.dart';

/// 架构重构 A3 / A4：「可以不给」的依赖只有 `HostSlot` 一种写法。
///
/// 装配类的**形状**（参数全 required、类型不可空、无缺省值；没有工厂；没有公开的可写 / 可空字段与
/// setter）由 fushi_lints 规则 `fushi_host_assembly_shape` 按 `@hostAssembly` 注解走 AST 守
/// （`packages/fushi_lints/lib/src/rules/host_assembly_shape.dart`）：参数类型取解析出的元素，
/// `this.x` / `super.x` 与折行的长函数类型都认得出；构造器收 `HostSlot` 的类没标注解同样报。
///
/// 这里只剩规则管不到的两件跨文件的事：
/// - 下面这些类必须标着 `@hostAssembly`（它们的构造器不一定收 `HostSlot`，摘掉标记规则就不再看它）；
/// - `.partial` / `.probe` 这类「只给用得到的」测试入口不进生产代码。
String _read(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

Iterable<File> _dartFiles(String dir) => Directory(dir)
    .listSync(recursive: true)
    .whereType<File>()
    .where((File f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'));

/// 去掉整行注释（文档注释里会出现示例代码）。
String _withoutCommentLines(String source) => source
    .split('\n')
    .map((String l) => l.trimLeft().startsWith('//') ? '' : l)
    .join('\n');

void main() {
  const List<String> dirs = <String>[
    'lib',
    '../fushi_server/lib',
    '../../fushi/lib',
  ];

  test('这些装配类都标着 @hostAssembly（摘掉标记即红）', () {
    final RegExp marked = RegExp(
      r'^@hostAssembly\n(?:abstract |final |base |sealed |interface )*class (\w+)',
      multiLine: true,
    );
    final Set<String> names = <String>{
      for (final String dir in dirs)
        for (final File f in _dartFiles(dir))
          for (final RegExpMatch m in marked.allMatches(
            _withoutCommentLines(_read(f.path)),
          ))
            m.group(1)!,
    };
    expect(
      names,
      containsAll(<String>[
        'FushiSyncServer',
        'FushiHostInternals',
        'FushiHostAssembly',
        'LibraryHostModules',
        'LibraryHostDependencies',
        'EngineHostBindings',
        'AppHostServices',
        'AppLibraryHost',
        'InterconnectHostRuntime',
        'LibraryHostContext',
        'LocalLibraryHostService',
        'LocalDictionaryLibraryHost',
        'LocalBookLibraryHost',
        'LocalPdfBookImportHost',
        'LocalMangaLibraryHost',
        'LocalAudioSourceLibraryHost',
        'LocalAudiobookLibraryHost',
        'LocalVideoLibraryHost',
        'LocalVideoMetadataHost',
        'LocalLibrarySyncStateHost',
        'LocalProfileTransferHost',
        'LocalLivePositionWriteHost',
        'LocalProgressOnlyHost',
        'OnlineLibraryHostEndpoint',
        'DownloadRuntimeAssembly',
        'VideoDownloadPipelineHooks',
      ]),
    );
  });

  test('lib 里没有「只给用得到的」测试入口：.partial / .probe 只在测试目录', () {
    final List<String> offenders = <String>[];
    final RegExp entry = RegExp(
      r'\b(LocalLibraryHostService|FushiHostAssembly|FushiSyncServer|'
      r'AppHostServices)\.partial\b|\bLibraryHostModules\.probe\b',
    );
    for (final String dir in dirs) {
      for (final File f in _dartFiles(dir)) {
        if (entry.hasMatch(_withoutCommentLines(_read(f.path)))) {
          offenders.add(f.path.replaceAll('\\', '/'));
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '生产装配只有逐个明说的主构造器；测试用 '
          'packages/fushi_engine/test/support/host_test_assembly.dart 的夹具',
    );
  });
}
