import 'dart:convert';

import 'package:glob/glob.dart';
import 'package:path/path.dart' as p;

/// 机器生成的源文件怎么认：文件名合一个生成模式（[generatedSourcePatterns]），**而且**文件头几行带
/// 「generated」字样（[hasGeneratedMarker]）。只按文件名认的话，把手写文件起名 `foo.g.dart` 就能整份
/// 躲开规则。
///
/// 两处用它，判据只在这里写一次：门（`gate/repo_checks.dart`）放行 `analyzer: exclude:` 挡住的生成
/// 文件；`fushi_boundary_failures_are_exceptions` 的运行期失败派生不进生成库——生成代码里的 `Error`
/// 是生成器的契约（同第三方包），改法在生成器那边，不在调用方逐处收（`strings.g.dart` 一份 3 千万
/// 字节，进了派生还会把分析器内存撑爆）。
const List<String> generatedSourcePatterns = <String>[
  '**.g.dart',
  '**.freezed.dart',
  '**/generated_plugin_registrant.dart',
];

final List<Glob> _globs = <Glob>[
  for (final String pattern in generatedSourcePatterns)
    Glob(pattern, context: p.posix),
];

/// [content] 的文件头（前 5 行）带不带生成标记。
bool hasGeneratedMarker(String content) => const LineSplitter()
    .convert(content.length > 4096 ? content.substring(0, 4096) : content)
    .take(5)
    .join(' ')
    .toLowerCase()
    .contains('generated');

/// [posixPath]（`/` 分隔，相对或 `package:` URI 的路径部分都行）合不合生成模式。
bool matchesGeneratedPattern(String posixPath) =>
    _globs.any((Glob g) => g.matches(posixPath));

/// [posixPath] 是不是机器生成的源文件；[content] 只在文件名合模式时才取。
bool isGeneratedSource(String posixPath, String Function() content) =>
    matchesGeneratedPattern(posixPath) && hasGeneratedMarker(content());
