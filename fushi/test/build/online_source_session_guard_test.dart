// tests-for-changes: fushi/lib/src/**

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

/// 在线源的「取数」只经 [OnlineSourceSession]（架构重构 M3，审计 ops-reimplements-catalog）。
///
/// 以前源浏览页、AI 操作目录（search / browse / filters）、找片渠道、漫画全局搜索、
/// 发现页热门行各自直接摸 Mihon / LNReader runtime，手工维持「先取源的默认筛选再搜」
/// 之类的调用顺序，有的照做、有的没照做（找片渠道与全局搜索不取默认筛选）。
///
/// 收口靠类型，不靠变量名：取目录的方法（列表 / 搜索 / 筛选）只在完整运行时类型
/// `MihonRuntime` / `AnimeMihonRuntime` / `LnReaderRuntime` 上；`MihonManager.runtime`
/// / `animeRuntime` 与 `LnReaderManager.runtime` 对外只给不带这些方法的窄类型
/// （`MihonHostRuntime` / `AnimeMihonHostRuntime` / `LnReaderHostRuntime`），完整
/// 类型经库私有字段只给同库（part）的 Session。这条守卫钉住剩下的两个口子：
/// 1. 完整类型名只许出现在实现、装配与 Session 所在的文件里——别处既拿不到完整
///    类型的值，也不许 `as` / `is` 把窄类型转回去。「完整类型」不手写名单：扫
///    `lib/src` 里所有经 `extends` / `implements` / `with`（含间接）够到这三个
///    接口的类与 typedef（如 `MihonBridgeRuntime`、`DesktopMihonRuntime`、
///    `WebViewLnReaderRuntime`），以后新加的实现自动纳入，转成具体实现类同样被抓；
/// 2. 两个 Session 必须是 manager 的 part（不是独立库），否则库私有字段就够不着、
///    有人会把完整运行时重新公开出来。
void main() {
  /// 完整运行时类型（带取目录方法）：三个接口及 `lib/src` 里一切（间接）实现它们的类型。
  final Set<String> fullRuntimeTypes = fullRuntimeTypeClosure(
    'lib/src',
    const <String>{'MihonRuntime', 'AnimeMihonRuntime', 'LnReaderRuntime'},
  );

  /// 允许出现完整运行时类型的文件（相对 `lib/src/`）及理由。
  const Map<String, String> allowed = <String, String>{
    'media/manga/mihon/mihon_runtime.dart': '类型定义处',
    'media/manga/mihon/mihon_bridge_runtime.dart': '桌面 / Android 共用的桥实现',
    'media/manga/mihon/android_mihon_runtime.dart': 'Android 原生宿主实现',
    'media/manga/mihon/desktop_mihon_runtime.dart': '桌面 sidecar 实现',
    'media/manga/mihon/mihon_runtime_factory.dart': '按平台造运行时',
    'media/manga/mihon/mihon_manager.dart': '持有完整运行时，对外只给窄类型',
    'media/manga/mihon/mihon_source_session.dart': 'manager 的 part，唯一取目录处',
    'media/novel/online/lnreader_runtime.dart': '类型定义与 WebView 实现',
    'media/novel/online/lnreader_manager.dart': '持有完整运行时，对外只给窄类型',
    'media/novel/online/lnreader_source_session.dart': 'manager 的 part，唯一取目录处',
    'restricted/full/online_novel_install.dart': '装配：造 WebView 运行时交给 manager',
    'restricted/full/mihon_install.dart': 'MihonFeature 的实现：造共享运行时交给 manager',
  };

  test('完整类型集合自动含（间接）实现类', () {
    // 守卫自检：若类声明解析失效，集合会退回三个接口名，转成具体类的写法就漏了。
    expect(
      fullRuntimeTypes,
      containsAll(<String>[
        'MihonBridgeRuntime',
        'DesktopMihonRuntime',
        'AndroidMihonRuntime',
        'WebViewLnReaderRuntime',
      ]),
    );
    final Set<String> probe = fullRuntimeTypeClosureOf(
      <String>[
        <String>[
          'abstract class A implements Foo, Bar {}',
          'class B extends A with M {}',
          'final class C<T extends Foo> extends B {}',
          '// class Z implements Foo {}',
        ].join('\n'),
        'typedef D = C<int>;\nclass E<T extends Foo> implements Other {}',
      ],
      const <String>{'Foo'},
    );
    expect(probe, <String>{'Foo', 'A', 'B', 'C', 'D'});
  });

  test('完整运行时类型（带列表 / 搜索 / 筛选）只在实现、装配与 Session 里出现', () {
    final List<String> offenders = <String>[];
    for (final SourceFile file in dartSourcesUnder('lib/src')) {
      final String rel = file.path.replaceFirst('lib/src/', '');
      if (allowed.containsKey(rel)) continue;
      if (!fullRuntimeTypes.any(file.text.contains)) continue;
      final CompilationUnit unit = parseString(
        content: file.text,
        throwIfDiagnostics: false,
      ).unit;
      final Set<int> seenOffsets = <int>{};
      for (final NamedType t in nodesOf<NamedType>(unit)) {
        if (t.thisOrAncestorOfType<Comment>() != null) continue;
        final String name = t.name.lexeme;
        if (fullRuntimeTypes.contains(name) && seenOffsets.add(t.name.offset)) {
          final int line = unit.lineInfo.getLocation(t.name.offset).lineNumber;
          offenders.add('$rel:$line $name');
        }
      }
      for (final SimpleIdentifier id in nodesOf<SimpleIdentifier>(unit)) {
        if (id.thisOrAncestorOfType<Comment>() != null) continue;
        if (fullRuntimeTypes.contains(id.name) && seenOffsets.add(id.offset)) {
          final int line = unit.lineInfo.getLocation(id.offset).lineNumber;
          offenders.add('$rel:$line ${id.name}');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '取源的列表 / 搜索 / 筛选走 MihonSourceSession / LnReaderSourceSession，'
          '调用顺序（先取默认筛选再搜等）只在 Session 里写一次；消费方用 '
          'MihonHostRuntime / AnimeMihonHostRuntime / LnReaderHostRuntime。',
    );
  });

  test('manager 对外只给窄类型，完整类型只经库私有字段给 part 里的 Session', () {
    final String mihon = maskComments(
      File('lib/src/media/manga/mihon/mihon_manager.dart').readAsStringSync(),
    );
    expect(mihon, contains("part 'mihon_source_session.dart';"));
    expect(mihon, contains('MihonHostRuntime get runtime => _runtime;'));
    expect(mihon, contains('AnimeMihonHostRuntime get animeRuntime =>'));
    expect(mihon, isNot(contains('final MihonRuntime runtime;')));
    final String lnReader = maskComments(
      File(
        'lib/src/media/novel/online/lnreader_manager.dart',
      ).readAsStringSync(),
    );
    expect(lnReader, contains("part 'lnreader_source_session.dart';"));
    expect(lnReader, contains('LnReaderHostRuntime get runtime => _runtime;'));
    expect(lnReader, isNot(contains('final LnReaderRuntime runtime;')));
    for (final String part in <String>[
      'lib/src/media/manga/mihon/mihon_source_session.dart',
      'lib/src/media/novel/online/lnreader_source_session.dart',
    ]) {
      expect(
        maskComments(File(part).readAsStringSync()),
        contains('part of '),
        reason: '$part 必须是 manager 的 part，才够得着库私有的完整运行时',
      );
    }
  });

  test('窄类型上没有取目录的方法', () {
    final String mihon = maskComments(
      File('lib/src/media/manga/mihon/mihon_runtime.dart').readAsStringSync(),
    );
    final String lnReader = maskComments(
      File(
        'lib/src/media/novel/online/lnreader_runtime.dart',
      ).readAsStringSync(),
    );
    String body(String code, String header) {
      final ClassDeclaration host = parseString(content: code).unit.declarations
          .whereType<ClassDeclaration>()
          .singleWhere(
            (ClassDeclaration d) =>
                d.namePart.typeName.lexeme == header.split(' ')[3],
          );
      expect(host.toSource(), startsWith(header));
      return host.toSource();
    }

    final RegExp catalogue = RegExp(
      r'\b(?:getFilters|getPopular|getLatest|search|getAnimeFilters|'
      r'getPopularAnime|getLatestAnime|searchAnime|popular)\(',
    );
    for (final String host in <String>[
      body(mihon, 'abstract interface class MihonHostRuntime {'),
      body(mihon, 'abstract interface class AnimeMihonHostRuntime {'),
      body(lnReader, 'abstract interface class LnReaderHostRuntime {'),
    ]) {
      expect(catalogue.hasMatch(host), isFalse, reason: host.split('\n').first);
    }
  });

  test('白名单文件都还在', () {
    for (final String rel in allowed.keys) {
      expect(File('lib/src/$rel').existsSync(), isTrue, reason: rel);
    }
  });
}

/// [source] 里每个类型声明的直接超类型名：`extends` / `with` / `implements` / mixin 的
/// `on`，以及 `class X = A with B;`、`typedef D = C<int>;` 的目标。按语法树取：注释不是
/// AST 节点，泛型参数表（`<T extends X>`）也不会被当成超类型子句。
Map<String, Set<String>> _directSupertypesIn(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final Map<String, Set<String>> supers = <String, Set<String>>{};
  void add(String name, Iterable<NamedType> types) => supers
      .putIfAbsent(name, () => <String>{})
      .addAll(types.map((NamedType t) => t.name.lexeme));
  for (final CompilationUnitMember d in unit.declarations) {
    switch (d) {
      case ClassDeclaration():
        add(d.namePart.typeName.lexeme, <NamedType>[
          ?d.extendsClause?.superclass,
          ...?d.withClause?.mixinTypes,
          ...?d.implementsClause?.interfaces,
        ]);
      case MixinDeclaration():
        add(d.name.lexeme, <NamedType>[
          ...?d.onClause?.superclassConstraints,
          ...?d.implementsClause?.interfaces,
        ]);
      case ClassTypeAlias():
        add(d.name.lexeme, <NamedType>[
          d.superclass,
          ...d.withClause.mixinTypes,
          ...?d.implementsClause?.interfaces,
        ]);
      case GenericTypeAlias(type: final NamedType target):
        add(d.name.lexeme, <NamedType>[target]);
      default:
        break;
    }
  }
  return supers;
}

/// 从 [roots] 出发，求 [sources]（每项一个文件）里经 `extends` / `implements` / `with`
/// / typedef 别名（含间接）够到它们的全部类型名（含 [roots] 自身）。
Set<String> fullRuntimeTypeClosureOf(
  Iterable<String> sources,
  Set<String> roots,
) {
  final Map<String, Set<String>> supers = <String, Set<String>>{};
  for (final String source in sources) {
    _directSupertypesIn(source).forEach(
      (String name, Set<String> ups) =>
          supers.putIfAbsent(name, () => <String>{}).addAll(ups),
    );
  }
  final Set<String> closure = <String>{...roots};
  bool grew = true;
  while (grew) {
    grew = false;
    supers.forEach((String name, Set<String> ups) {
      if (!closure.contains(name) && ups.any(closure.contains)) {
        closure.add(name);
        grew = true;
      }
    });
  }
  return closure;
}

/// [fullRuntimeTypeClosureOf] 作用于 [root] 下全部 `.dart`（每个文件各自解析）。
Set<String> fullRuntimeTypeClosure(String root, Set<String> roots) =>
    fullRuntimeTypeClosureOf(<String>[
      for (final SourceFile file in dartSourcesUnder(root)) file.text,
    ], roots);
