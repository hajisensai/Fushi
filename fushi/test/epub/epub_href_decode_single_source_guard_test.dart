// tests-for-changes: packages/fushi_engine/lib/epub/**
// tests-for-changes: fushi/lib/src/epub/**
// tests-for-changes: fushi/lib/src/reader/**
// tests-for-changes: fushi/lib/src/pages/implementations/reader_fushi/**

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/pref_key_source_scan.dart' show enclosingDeclarationPath;
import '../helpers/source_corpus.dart';

/// BUG-6169 守卫：EPUB 书内引用（href / src / 阅读器 `/epub/` URL 的 path 与锚点）的
/// percent 解码只有一份实现，`decodeEpubHrefComponent`
/// （packages/fushi_engine/lib/epub/epub_book.dart）。
///
/// 起因（外部 PR #5260 审查）：解析器、目录锚点、内链、插图 key 各自裸调
/// `Uri.decodeComponent` / `Uri.decodeFull`，口径漂开——解析器对 `image%FF.jpg` 退回原文，
/// 阅读器回传侧（`ImageRevealKey.normalize`）直接抛 FormatException；字面非 ASCII 混写
/// 转义（`第%201章`）一侧解得开一侧原样返回；`chapterIndexForHref` 对已解码的目录 href
/// 又解一次。收成一份后，受守卫范围里再出现裸 `Uri.decode*` 就等于把漂移放回来：要解
/// 书内引用改调 `decodeEpubHrefComponent`（路径：`resolveImageHref` /
/// `epubPathOfResourceUrlPath`；锚点：`tocHrefFragment`）。
///
/// 判据按语法树：接收者是 `Uri`（含 `prefix.Uri`）的 `decodeComponent` / `decodeFull` /
/// `decodeQueryComponent`，调用与 tear-off 都算；注释 / 字符串里的同名文本不算。
void main() {
  /// EPUB 解析与阅读模块（相对 fushi/），整片受守卫。
  const List<String> moduleRoots = <String>[
    '../packages/fushi_engine/lib/epub',
    'lib/src/epub',
    'lib/src/reader',
    'lib/src/pages/implementations/reader_fushi',
  ];

  /// 模块目录外、但处理 EPUB 书内引用的单个文件。
  const List<String> moduleFiles = <String>[
    'lib/src/pages/implementations/reader_fushi_page.dart',
    'lib/src/pages/implementations/illustrations_viewer_page.dart',
    // EPUB → 漫画转化按插图引用取页图。
    '../packages/fushi_engine/lib/media/manga/manga_archive_importer.dart',
  ];

  /// 唯一允许的位置：`文件 :: 所在声明`。
  const String allowed =
      '../packages/fushi_engine/lib/epub/epub_book.dart :: '
      'decodeEpubHrefComponent';

  /// 受守卫文件里解码的不是 EPUB 书内引用的声明：`文件 :: 所在声明` → 理由。
  const Map<String, String> exempt = <String, String>{
    '../packages/fushi_engine/lib/media/manga/manga_archive_importer.dart :: '
            'MangaArchiveImporter._normalizeArchiveName':
        'mokuro 的 img_path 与 zip 条目名对齐，不是 EPUB 书内引用',
  };

  test('受守卫文件里裸 Uri.decode* 只在 decodeEpubHrefComponent 里', () {
    final Map<String, String> sources = <String, String>{
      for (final String root in moduleRoots)
        for (final SourceFile f in dartSourcesUnder(root)) f.path: f.text,
      for (final String path in moduleFiles)
        path: File(path).readAsStringSync(),
    };
    expect(sources.length, greaterThan(40), reason: '守卫自身失效：扫描面几乎为空');

    final List<String> offenders = <String>[];
    final Set<String> seen = <String>{};
    for (final MapEntry<String, String> e in sources.entries) {
      for (final String declaration in bareUriDecodes(e.value)) {
        final String site = '${e.key} :: $declaration';
        seen.add(site);
        if (site == allowed || exempt.containsKey(site)) continue;
        offenders.add(site);
      }
    }
    expect(seen, contains(allowed), reason: '守卫自身失效：没在单一实现里认出解码调用');
    expect(
      exempt.keys.where((String site) => !seen.contains(site)),
      isEmpty,
      reason: '豁免项已经不存在，删掉对应登记',
    );
    expect(
      offenders,
      isEmpty,
      reason: '这些地方裸调了 Uri.decode*：EPUB 书内引用改走 decodeEpubHrefComponent',
    );
  });

  group('判据自检', () {
    test('调用、tear-off、带前缀的 Uri 都认，注释与字符串不认', () {
      expect(
        bareUriDecodes('''
import 'dart:core' as core;
String a(String s) => Uri.decodeComponent(s);
String b(String s) => Uri.decodeFull(s);
Iterable<String> c(List<String> s) => s.map(Uri.decodeQueryComponent);
String d(String s) => core.Uri.decodeComponent(s);
// Uri.decodeComponent(s)
const String e = 'Uri.decodeComponent(s)';
String f(String s) => decodeEpubHrefComponent(s);
class K { String g(String s) => Uri.decodeComponent(s); }
'''),
        <String>['a', 'b', 'c', 'd', 'K.g'],
      );
    });
  });
}

const Set<String> _decodeNames = <String>{
  'decodeComponent',
  'decodeFull',
  'decodeQueryComponent',
};

/// [source] 里每处裸 `Uri.decode*`（调用或 tear-off）所在的声明路径，按出现顺序。
List<String> bareUriDecodes(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _UriDecodeScan scan = _UriDecodeScan();
  unit.accept(scan);
  return <String>[
    for (final AstNode n in scan.hits) enclosingDeclarationPath(n),
  ];
}

/// [node] 是否指 `Uri` 类本身（`Uri` 或 `prefix.Uri`）。
bool _isUriType(Expression? node) => switch (node) {
  SimpleIdentifier(:final String name) => name == 'Uri',
  PrefixedIdentifier(:final SimpleIdentifier identifier) =>
    identifier.name == 'Uri',
  _ => false,
};

final class _UriDecodeScan extends RecursiveAstVisitor<void> {
  final List<AstNode> hits = <AstNode>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (_decodeNames.contains(node.methodName.name) &&
        _isUriType(receiverOf(node))) {
      hits.add(node);
    }
    super.visitMethodInvocation(node);
  }

  /// tear-off：`Uri.decodeComponent`。
  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (_decodeNames.contains(node.identifier.name) &&
        node.prefix.name == 'Uri') {
      hits.add(node);
    }
    super.visitPrefixedIdentifier(node);
  }

  /// tear-off：`prefix.Uri.decodeComponent`。
  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (_decodeNames.contains(node.propertyName.name) &&
        _isUriType(receiverOf(node))) {
      hits.add(node);
    }
    super.visitPropertyAccess(node);
  }
}
