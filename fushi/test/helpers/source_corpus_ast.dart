/// 共享扫描语料（`source_corpus.dart`）的语法树：每个 [SourceFile] 第一次取 [SourceFileAst.unit]
/// 时解析一次，之后缓存。单列一个文件，是为了让语料本体不依赖 `package:analyzer`
/// （纯 Dart 包的守卫也用语料，它们不声明 analyzer 依赖）。
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';

import 'source_corpus.dart';

final Expando<CompilationUnit> _units = Expando<CompilationUnit>(
  'SourceFile.unit',
);

/// [SourceFile] 的未解析语法树。
extension SourceFileAst on SourceFile {
  /// `parseString(content: text, throwIfDiagnostics: false)` 的结果（按文件缓存）。
  CompilationUnit get unit => _units[this] ??= parseString(
    content: text,
    throwIfDiagnostics: false,
  ).unit;
}
