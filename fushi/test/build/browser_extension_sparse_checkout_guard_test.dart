// tests-for-changes: .github/workflows/main.yml test/js/** tools/browser-extension/** tools/popup/**

/// main.yml 的 browser-extension job 是稀疏检出：它跑的 JS 脚本读到清单外的文件，本机全绿、
/// CI 上才 ENOENT（reader_engine_modes.test.mjs 读 native/fushi_compute 的 fold.rs）。
/// 这里把这些脚本里写着的仓库内相对路径全部找出来，逐个核对清单盖住了它。
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../helpers/workflow_yaml.dart';

/// 该 job 执行的脚本所在目录（相对仓库根）。
const List<String> _kScriptRoots = <String>[
  'test/js',
  'tools/browser-extension',
  'tools/popup',
];

/// `"../../a/b"`：整段写在一个字面量里。
final RegExp _kRelativeLiteral = RegExp(r'''(["'`])((?:\.\./)+[^"'`$\n]*)\1''');

/// `join(here, '..', '..', 'a', 'b')`：逐段写。
final RegExp _kJoinedSegments = RegExp(
  r'''["']\.\.["'](?:\s*,\s*["'][^"'\n]*["'])+''',
);

/// [source] 里写着的、以 `..` 开头的相对路径。
Set<String> relativePathsIn(String source) => <String>{
  for (final RegExpMatch m in _kRelativeLiteral.allMatches(source)) m[2]!,
  for (final RegExpMatch m in _kJoinedSegments.allMatches(source))
    RegExp(
      r'''["']([^"'\n]*)["']''',
    ).allMatches(m[0]!).map((RegExpMatch s) => s[1]!).join('/'),
};

/// 非 cone 模式的清单行（`/a/`、`/a/b.rs`、`/packages/*/lib/`）是否检出 [path]。
bool isCheckedOut(List<String> patterns, String path) =>
    patterns.any((String pattern) {
      final String body = pattern.replaceAll(RegExp(r'^/|/$'), '');
      final String regex = body.split('*').map(RegExp.escape).join('[^/]*');
      return RegExp('^$regex(?:/|\$)').hasMatch(path);
    });

void main() {
  test('browser-extension 跑的脚本读到的仓库文件都在稀疏检出清单里', () {
    final String root = p.normalize(p.absolute('..'));
    final List<String> patterns = const LineSplitter()
        .convert(
          (workflowDirectSteps('main.yml', 'browser-extension').first['with']
                  as Map<Object?, Object?>)['sparse-checkout']!
              as String,
        )
        .where((String line) => line.isNotEmpty)
        .toList();

    final Set<String> seen = <String>{};
    final List<String> missing = <String>[];
    for (final String scriptRoot in _kScriptRoots) {
      for (final File entity
          in Directory(p.join(root, scriptRoot))
              .listSync(recursive: true, followLinks: false)
              .whereType<File>()
              .where(
                (File f) => f.path.endsWith('.js') || f.path.endsWith('.mjs'),
              )) {
        final String script = p.posix.joinAll(
          p.split(p.relative(entity.path, from: root)),
        );
        if (script.contains('/node_modules/')) continue;
        for (final String relative in relativePathsIn(
          entity.readAsStringSync(),
        )) {
          final String target = p.posix.normalize(
            p.posix.join(p.posix.dirname(script), relative),
          );
          // 不存在的是示例 / 网页路径，不是本仓文件；落在仓库外的同理。
          if (target == '.' ||
              target.startsWith('..') ||
              FileSystemEntity.typeSync(p.join(root, target)) ==
                  FileSystemEntityType.notFound) {
            continue;
          }
          seen.add(target);
          // 中间目录（拼路径的前半段）由写全的那条核对；清单里有它的子项就算数。
          final bool covered =
              isCheckedOut(patterns, target) ||
              patterns.any((String s) => s.startsWith('/$target/'));
          if (!covered) missing.add('$script -> $target');
        }
      }
    }
    expect(
      missing,
      isEmpty,
      reason:
          '把这些路径加进 .github/workflows/main.yml 里 browser-extension 的 '
          'sparse-checkout，否则 CI 上读不到文件。',
    );
    // 扫描没有空跑：两种写法各至少认出一个已知读取。
    expect(seen, contains('native/fushi_compute/src/parse/fold.rs'));
    expect(seen, contains('fushi/assets/lnreader'));
  });

  test('判据自检（变异）', () {
    expect(
      relativePathsIn('new URL("../../native/x/fold.rs", import.meta.url)'),
      <String>{'../../native/x/fold.rs'},
    );
    expect(
      relativePathsIn("path.join(here, '..', '..', 'fushi', 'assets')"),
      <String>{'../../fushi/assets'},
    );
    const List<String> patterns = <String>[
      '/test/js/',
      '/native/x/fold.rs',
      '/packages/*/lib/',
    ];
    expect(isCheckedOut(patterns, 'native/x/fold.rs'), isTrue);
    expect(isCheckedOut(patterns, 'native/x/other.rs'), isFalse);
    expect(isCheckedOut(patterns, 'packages/a/lib/b.dart'), isTrue);
    expect(isCheckedOut(patterns, 'packages/a/test/b.dart'), isFalse);
  });
}
