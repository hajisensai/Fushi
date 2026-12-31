// tests-for-changes: fushi/lib/src/**

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/updates/update_feed_kind.dart';
import 'package:path/path.dart' as p;

import '../../helpers/ast_receiver.dart';
import '../../helpers/dart_decl_ast.dart';
import '../../helpers/source_corpus.dart';
import '../../helpers/source_corpus_ast.dart';

/// 类型声明 / 顶层里抽出的成员条目（字段按每个声明的变量展开）。
class _MemberEntry {
  const _MemberEntry({
    required this.name,
    required this.node,
    required this.memberNode,
    required this.declaredType,
    required this.isField,
    required this.hasInitializer,
  });

  final String name;

  /// 成员的声明本体：字段为对应的 [VariableDeclaration]，方法 / 构造器为成员本身。
  final AstNode node;

  /// 外层声明（检查完整声明文本如字段类型时用）。
  final AstNode memberNode;

  /// 字段的声明类型或方法的返回类型。
  final TypeAnnotation? declaredType;
  final bool isField;
  final bool hasInitializer;
}

/// 在线源宿主（Mihon / LNReader / 以后的宿主）的扩展管理只有一套：仓库 / 目录 /
/// 安装 / 更新 / 已装源列表的机制在 `lib/src/media/online/host/`，宿主只实现
/// `OnlineSourceHost` 契约并提供自己的卡片。审计 online-host-twin-stacks 记录的
/// 问题是两套各写一份、一边修了另一边漏——这里把「再长出第二份」判红。
void main() {
  List<SourceFile> libSources() => dartSourcesUnder('lib/src');

  List<File> dartFiles(Directory dir) => dir.existsSync()
      ? dir
            .listSync(recursive: true)
            .whereType<File>()
            .where((File f) => f.path.endsWith('.dart'))
            .toList(growable: false)
      : const <File>[];

  String rel(File f) => f.path.replaceAll('\\', '/');

  /// 具体宿主 manager 的库（以 `lib/` 为根的相对路径）。
  const Set<String> concreteHostLibraries = <String>{
    'src/media/manga/mihon/mihon_manager.dart',
    'src/media/novel/online/lnreader_manager.dart',
  };

  /// [source]（位于仓库相对路径 [path]）里每条 import / export 指令的目标库
  /// （以 `lib/` 为根）。按语法树解析指令的 URI，不看行尾：`show` / `hide` / `as`
  /// 与相对路径都算（复审：旧正则要求 `.dart';` 紧跟路径，带 show 的 import 漏判）。
  Set<String> importedLibraries(String path, String source) {
    final String dir = p.posix.dirname(path);
    final CompilationUnit unit = parseString(
      content: source,
      throwIfDiagnostics: false,
    ).unit;
    final Set<String> out = <String>{};
    for (final Directive d in unit.directives) {
      if (d is! NamespaceDirective) continue;
      final String? uri = d.uri.stringValue;
      if (uri == null) continue;
      if (uri.startsWith('package:fushi/')) {
        out.add(uri.substring('package:fushi/'.length));
      } else if (!uri.contains(':')) {
        out.add(
          p.posix.relative(
            p.posix.normalize(p.posix.join(dir, uri)),
            from: 'lib',
          ),
        );
      }
    }
    return out;
  }

  bool importsConcreteHost(String path, String source) =>
      importedLibraries(path, source).any(concreteHostLibraries.contains);

  /// [cls] 是否实现了 `DirectInstallSourceHost<...>` 或
  /// `VerifiedInstallSourceHost<...>` 契约。
  bool implementsSourceHost(ClassDeclaration cls) {
    final ImplementsClause? clause = cls.implementsClause;
    if (clause == null) return false;
    for (final NamedType t in clause.interfaces) {
      final String name = t.name.lexeme;
      if ((name == 'DirectInstallSourceHost' ||
              name == 'VerifiedInstallSourceHost') &&
          t.typeArguments != null) {
        return true;
      }
    }
    return false;
  }

  /// [unit] 里实现了宿主契约的类名。
  Set<String> hostClassNames(CompilationUnit unit) => <String>{
    for (final CompilationUnitMember m in unit.declarations)
      if (m is ClassDeclaration && implementsSourceHost(m))
        m.namePart.typeName.lexeme,
  };

  _MemberEntry variableEntry(
    VariableDeclaration v,
    AstNode declaration,
    TypeAnnotation? type,
  ) => _MemberEntry(
    name: v.name.lexeme,
    node: v,
    memberNode: declaration,
    declaredType: type,
    isField: true,
    hasInitializer: v.initializer != null,
  );

  /// 类型 [typeName] 的成员列表（字段按变量展开）。
  List<_MemberEntry> memberEntries(
    Iterable<ClassMember> members,
    String typeName,
  ) {
    final List<_MemberEntry> out = <_MemberEntry>[];
    for (final ClassMember member in members) {
      switch (member) {
        case FieldDeclaration():
          for (final VariableDeclaration v in member.fields.variables) {
            out.add(variableEntry(v, member, member.fields.type));
          }
        case MethodDeclaration():
          out.add(
            _MemberEntry(
              name: member.name.lexeme,
              node: member,
              memberNode: member,
              declaredType: member.returnType,
              isField: false,
              hasInitializer: false,
            ),
          );
        case ConstructorDeclaration():
          out.add(
            _MemberEntry(
              name: member.name?.lexeme ?? typeName,
              node: member,
              memberNode: member,
              declaredType: null,
              isField: false,
              hasInitializer: false,
            ),
          );
        case PrimaryConstructorBody():
          break;
      }
    }
    return out;
  }

  List<_MemberEntry> membersOfClass(ClassDeclaration cls) =>
      memberEntries(cls.body.members, cls.namePart.typeName.lexeme);

  /// 顶层声明 [decl] 的条目：各种类型取成员，顶层函数 / 变量自成一条——同文件的
  /// extension / mixin / 顶层函数同样够得着私有槽位，不能只看 class。
  List<_MemberEntry> entriesOf(CompilationUnitMember decl) => switch (decl) {
    ClassDeclaration() => membersOfClass(decl),
    MixinDeclaration() => memberEntries(decl.body.members, decl.name.lexeme),
    EnumDeclaration() => memberEntries(
      decl.body.members,
      decl.namePart.typeName.lexeme,
    ),
    ExtensionDeclaration() => memberEntries(
      decl.body.members,
      decl.name?.lexeme ?? 'extension',
    ),
    ExtensionTypeDeclaration() => memberEntries(
      decl.body.members,
      decl.namePart.typeName.lexeme,
    ),
    FunctionDeclaration() => <_MemberEntry>[
      _MemberEntry(
        name: decl.name.lexeme,
        node: decl,
        memberNode: decl,
        declaredType: decl.returnType,
        isField: false,
        hasInitializer: false,
      ),
    ],
    TopLevelVariableDeclaration() => <_MemberEntry>[
      for (final VariableDeclaration v in decl.variables.variables)
        variableEntry(v, decl, decl.variables.type),
    ],
    _ => const <_MemberEntry>[],
  };

  /// 解析源码里的成员；若 [source] 本身只是类体片段（守卫自测），包进合成类再解析。
  (CompilationUnit, List<_MemberEntry>) parseHostMembers(String source) {
    CompilationUnit unit = parseString(
      content: source,
      throwIfDiagnostics: false,
    ).unit;
    if (!unit.declarations.any(
      (CompilationUnitMember m) => m is ClassDeclaration,
    )) {
      unit = parseString(
        content: 'class _HostSnippet {\n$source\n}',
        throwIfDiagnostics: false,
      ).unit;
    }
    return (
      unit,
      <_MemberEntry>[
        for (final CompilationUnitMember decl in unit.declarations)
          ...entriesOf(decl),
      ],
    );
  }

  bool isNamedType(TypeAnnotation? type, String name) =>
      type is NamedType && type.name.lexeme == name;

  /// [unit] 里把 [hosts] 中的宿主装进裸 `OwnedSlot<Host>` 的宿主名。按类型实参表取，
  /// 类型标注与构造调用（`OwnedSlot<Host>(…)` 在未解析语法树里是方法调用，不是
  /// [NamedType]）都算。
  Set<String> bareOwnedSlotHosts(CompilationUnit unit, Set<String> hosts) {
    final Set<String> found = <String>{};
    for (final TypeArgumentList list in nodesOf<TypeArgumentList>(unit)) {
      if (list.thisOrAncestorOfType<Comment>() != null) continue;
      if (list.leftBracket.previous?.lexeme != 'OwnedSlot') continue;
      final TypeAnnotation? first = list.arguments.firstOrNull;
      if (first is NamedType && hosts.contains(first.name.lexeme)) {
        found.add(first.name.lexeme);
      }
    }
    return found;
  }

  /// [id] 是对本类成员的裸引用或 `this.x` 引用（排除 `other.x`）。
  bool isOwnMemberRef(SimpleIdentifier id) {
    final AstNode? parent = id.parent;
    if (parent is PrefixedIdentifier && identical(parent.identifier, id)) {
      return false;
    }
    if (parent is PropertyAccess && identical(parent.propertyName, id)) {
      return receiverOf(parent) is ThisExpression;
    }
    if (parent is MethodInvocation && identical(parent.methodName, id)) {
      final Expression? recv = receiverOf(parent);
      return recv == null || recv is ThisExpression;
    }
    return true;
  }

  /// [node] 里直接引用到的本类成员名集合（不含 [selfName]）。
  Set<String> memberIdentifiersIn(
    AstNode node,
    String selfName,
    Set<String> knownMembers,
  ) {
    final Set<String> out = <String>{};
    for (final SimpleIdentifier id in nodesOf<SimpleIdentifier>(node)) {
      if (id.thisOrAncestorOfType<Comment>() != null) continue;
      if (id.name == selfName || !knownMembers.contains(id.name)) continue;
      if (isOwnMemberRef(id)) out.add(id.name);
    }
    return out;
  }

  /// 槽位表达式 [expr] 是否只访问了 [allowed] 中的后台只读 / 登记成员。级联
  /// （`_slot..isBuilt`）的值是槽位本身，等于把整个槽位传出去，不算。
  bool isAllowedSlotAccess(Expression expr, Set<String> allowed) {
    final AstNode? parent = expr.parent;
    if (parent is PrefixedIdentifier && identical(parent.prefix, expr)) {
      return allowed.contains(parent.identifier.name);
    }
    if (parent is PropertyAccess &&
        !parent.isCascaded &&
        identical(receiverOf(parent), expr)) {
      return allowed.contains(parent.propertyName.name);
    }
    if (parent is MethodInvocation &&
        !parent.isCascaded &&
        identical(receiverOf(parent), expr)) {
      return allowed.contains(parent.methodName.name);
    }
    return false;
  }

  String? literalStringValue(Expression expr) => switch (expr) {
    SimpleStringLiteral() => expr.value,
    AdjacentStrings() => expr.stringValue,
    _ => null,
  };

  /// 字符串 [literal] 开头那段字面文本（插值串取第一个插值之前的部分）。
  String leadingText(StringLiteral literal) => switch (literal) {
    SimpleStringLiteral() => literal.value,
    AdjacentStrings() => leadingText(literal.strings.first),
    StringInterpolation() => switch (literal.elements.first) {
      final InterpolationString head => head.value,
      _ => '',
    },
  };

  test('守卫自测：带 show / as / hide 与相对路径的 import 都判红', () {
    const String at = 'lib/src/media/online/host/x_section.dart';
    for (final String source in <String>[
      "import 'package:fushi/src/media/manga/mihon/mihon_manager.dart' show MihonManager;",
      "import 'package:fushi/src/media/manga/mihon/mihon_manager.dart' as mihon;",
      'import "package:fushi/src/media/novel/online/lnreader_manager.dart";',
      "  import 'package:fushi/src/media/novel/online/lnreader_manager.dart'\n"
          '    hide LnReaderManager;',
      "import '../../manga/mihon/mihon_manager.dart' show MihonManager;",
    ]) {
      expect(importsConcreteHost(at, source), isTrue, reason: source);
    }
    expect(
      importsConcreteHost(
        at,
        "import 'package:fushi/src/media/online/host/online_source_host.dart';",
      ),
      isFalse,
    );
  });

  test('通用宿主 UI 与页面层不直接 import 具体宿主的 manager', () {
    // 宿主专属目录（manga/mihon、novel/online）里的页面本就是那个宿主的；
    // 通用层（online/、pages/）只能经 OnlineSourceHost 契约说话。
    final List<String> offenders = <String>[
      for (final Directory dir in <Directory>[
        Directory('lib/src/media/online'),
        Directory('lib/src/pages'),
      ])
        for (final File file in dartFiles(dir))
          if ((file.path.endsWith('_page.dart') ||
                  file.path.endsWith('_section.dart')) &&
              importsConcreteHost(rel(file), file.readAsStringSync()))
            rel(file),
    ];
    expect(
      offenders,
      isEmpty,
      reason: '通用 UI 只认 OnlineSourceHost 契约；要宿主专属能力就把它做成契约层。',
    );
  });

  test('仓库分组表头 / 目录 sliver / 乐观重排代际只在共用宿主 UI 里出现', () {
    // 这三样是两套各写一份时实际分叉过的机制（HBK-AUDIT-016 的重排代际只修了
    // 漫画那边）。定义处与共用层之外再出现，就是又长出了第二份。
    const List<String> mechanisms = <String>[
      'FushiFlatGroupHeader(',
      'ExtensionCatalogSliver(',
      '_reorderGeneration',
    ];
    const Set<String> allowed = <String>{
      // 分组标题的定义处。
      'lib/src/utils/components/fushi_flat_list.dart',
      'lib/src/media/manga/extension_management_tile.dart',
      'lib/src/media/online/host/online_extensions_section.dart',
      'lib/src/media/online/host/online_installed_sources_section.dart',
    };
    final List<String> offenders = <String>[
      for (final SourceFile file in libSources())
        if (!allowed.contains(file.path))
          for (final String token in mechanisms)
            if (file.text.contains(token)) '${file.path}: $token',
    ];
    expect(offenders, isEmpty);
  });

  test('每个扩展更新域都登记了宿主（更新提醒 / 自动更新从登记表派生）', () {
    final String registry =
        DartSource.library(
          'lib/src/models/online_sources_host.dart',
        ).declarationCode(
          '_extensionHostsForUpdateCheck',
          owner: 'OnlineSourcesHost',
        );
    final List<String> missing = <String>[
      for (final UpdateFeedKind kind in UpdateFeedKind.values)
        if (kind.name.endsWith('Extension') &&
            !registry.contains('UpdateFeedKind.${kind.name}:'))
          kind.name,
    ];
    expect(missing, isEmpty, reason: '扩展更新域没接宿主就不会有更新提醒');

    // 反向：实现了宿主契约的类都在登记表里有对应的域（按 updateFeedKind 语法树取）。
    for (final SourceFile file in libSources()) {
      if (!file.masked.contains('DirectInstallSourceHost') &&
          !file.masked.contains('VerifiedInstallSourceHost')) {
        continue;
      }
      final CompilationUnit unit = file.unit;
      for (final CompilationUnitMember decl in unit.declarations) {
        if (decl is! ClassDeclaration || !implementsSourceHost(decl)) continue;
        MethodDeclaration? getter;
        for (final ClassMember member in decl.body.members) {
          if (member is MethodDeclaration &&
              member.isGetter &&
              member.name.lexeme == 'updateFeedKind') {
            getter = member;
            break;
          }
        }
        expect(getter, isNotNull, reason: '${file.path} 没有 updateFeedKind');
        final Set<String> kinds = <String>{};
        for (final PrefixedIdentifier id in nodesOf<PrefixedIdentifier>(
          getter!.body,
        )) {
          if (id.thisOrAncestorOfType<Comment>() != null) continue;
          if (id.prefix.name == 'UpdateFeedKind' &&
              id.identifier.name.endsWith('Extension')) {
            kinds.add(id.identifier.name);
          }
        }
        for (final PropertyAccess pa in nodesOf<PropertyAccess>(getter.body)) {
          if (pa.thisOrAncestorOfType<Comment>() != null) continue;
          final Expression? recv = receiverOf(pa);
          if (recv is SimpleIdentifier &&
              recv.name == 'UpdateFeedKind' &&
              pa.propertyName.name.endsWith('Extension')) {
            kinds.add(pa.propertyName.name);
          }
        }
        expect(
          kinds,
          isNotEmpty,
          reason: '${file.path} 的 updateFeedKind 没有返回扩展更新域',
        );
        for (final String kindName in kinds) {
          expect(
            registry.contains('UpdateFeedKind.$kindName:'),
            isTrue,
            reason: '${file.path} 的 $kindName 没登记进宿主登记表',
          );
        }
      }
    }
  });

  // ── 「在用」登记：宿主的三种取法都由 OnlineHostSlot 提供 ─────────────────
  //
  // 复审 high：「在用」以前只有 Mihon 的 getter 写，只读在线小说时自动更新照样卸掉
  // 正在用的插件。之后两轮各留了一个「AppModel 里能不标在用地拿到宿主」的成员
  // （写死 getter 名的守卫、按 `OnlineHostAccess.updateCheck` 出现位置判的守卫），
  // 复审都实测加一个调它的用户侧入口、守卫照绿。现在 AppModel 里没有这种成员：
  // 用户侧只有 `OnlineHostSlot.obtain()`（取即标在用），后台检查的取法由槽位产出
  // 的登记行私有持有；剩下的不标在用的 API 只许出现在白名单成员里，按成员判。

  /// 不标在用的取法 → 只许出现在哪些 OnlineSourcesHost 成员里。
  const Map<String, Set<String>> unmarkedAccess = <String, Set<String>>{
    // 只读已建的宿主：后台探针（视频新集 / 漫画新章）与把偏好同步到已建实例。
    '.peekUnmarked': <String>{'updateProbes', 'setMangaCoverCacheMaxAgeDays'},
    // 后台更新检查的登记行只在登记表里产出。
    '.updateCheckRegistration(': <String>{'_extensionHostsForUpdateCheck'},
    // 登记行的取宿主只在后台探针里调。
    '.obtainForUpdateCheck(': <String>{'_runExtensionProbe'},
  };

  /// 后台检查的根成员：扩展宿主登记表与装整张探针表的 updateProbes（追更、
  /// 新集、扩展三类探针都在里面）。从它们出发的引用闭包里不许有用户侧取宿主。
  const Set<String> backgroundRoots = <String>{
    '_extensionHostsForUpdateCheck',
    'updateProbes',
  };

  /// 闭包到此为止的成员：它们自己的工作就是真实地在运行时上跑会话，取宿主时
  /// 标在用是对的，不是「检查把自己判成在用」。
  /// - mangaDownloadService：探针为订阅作品发现新章时入队自动下载，下载队列跑
  ///   起来就是在用扩展取页，此时自动更新重启运行时会打断下载。
  const Set<String> realUseBoundaries = <String>{'mangaDownloadService'};

  /// 后台闭包里允许从槽位读取的成员（不标在用）。
  const Set<String> backgroundSlotMembers = <String>{
    'peekUnmarked',
    'isBuilt',
    'updateCheckRegistration',
    'runtime',
  };

  /// 违规项。[source] 是 OnlineSourcesHost 源码（语法树自动忽略注释），[hosts] 是宿主类名。
  List<String> hostAccessOffenders(String source, Set<String> hosts) {
    final (CompilationUnit unit, List<_MemberEntry> all) = parseHostMembers(
      source,
    );
    final List<String> offenders = <String>[
      for (final String host in bareOwnedSlotHosts(unit, hosts))
        '$host 装在裸 OwnedSlot 里（必须用 OnlineHostSlot，取宿主才带在用登记）',
    ];

    void checkUnmarked(String owner, String token) {
      final Set<String>? allowed = unmarkedAccess[token];
      if (allowed == null || !allowed.contains(owner)) {
        offenders.add('$owner 用了不标在用的 $token');
      }
    }

    for (final _MemberEntry m in all) {
      for (final PrefixedIdentifier id in nodesOf<PrefixedIdentifier>(m.node)) {
        if (id.thisOrAncestorOfType<Comment>() != null) continue;
        final String prop = id.identifier.name;
        if (prop == 'peekUnmarked') {
          checkUnmarked(m.name, '.peekUnmarked');
        } else if (prop == 'updateCheckRegistration') {
          checkUnmarked(m.name, '.updateCheckRegistration(');
        } else if (prop == 'obtainForUpdateCheck') {
          checkUnmarked(m.name, '.obtainForUpdateCheck(');
        }
      }
      for (final PropertyAccess pa in nodesOf<PropertyAccess>(m.node)) {
        if (pa.thisOrAncestorOfType<Comment>() != null) continue;
        final String prop = pa.propertyName.name;
        if (prop == 'peekUnmarked') {
          checkUnmarked(m.name, '.peekUnmarked');
        } else if (prop == 'updateCheckRegistration') {
          checkUnmarked(m.name, '.updateCheckRegistration(');
        } else if (prop == 'obtainForUpdateCheck') {
          checkUnmarked(m.name, '.obtainForUpdateCheck(');
        }
      }
      for (final MethodInvocation call in nodesOf<MethodInvocation>(m.node)) {
        if (call.thisOrAncestorOfType<Comment>() != null) continue;
        if (receiverOf(call) == null) continue;
        final String method = call.methodName.name;
        if (method == 'peekUnmarked') {
          checkUnmarked(m.name, '.peekUnmarked');
        } else if (method == 'updateCheckRegistration') {
          checkUnmarked(m.name, '.updateCheckRegistration(');
        } else if (method == 'obtainForUpdateCheck') {
          checkUnmarked(m.name, '.obtainForUpdateCheck(');
        }
      }
    }

    // 槽位只许是字段：`late final OnlineHostSlot<X> name = OnlineHostSlot<X>(...)`。
    // 槽位工厂（返回槽位的函数 / getter）谁都能调来现建一个槽位再 obtain，等于
    // 绕过槽位多建一份宿主，后台闭包也只认得字段名（第 6 轮复审：
    // `_mihonManagerSlotFor(...).obtain()` 让本守卫全绿）。所以构造与返回槽位都
    // 只许出现在槽位字段的声明里。
    final Set<String> slots = <String>{
      for (final _MemberEntry m in all)
        if (m.isField &&
            m.hasInitializer &&
            isNamedType(m.declaredType, 'OnlineHostSlot'))
          m.name,
    };
    for (final _MemberEntry m in all) {
      if (slots.contains(m.name)) continue;
      final bool constructsSlot = callsNamed(
        m.node,
        'OnlineHostSlot',
      ).isNotEmpty;
      final bool returnsSlot = isNamedType(m.declaredType, 'OnlineHostSlot');
      if (constructsSlot || returnsSlot) {
        offenders.add('${m.name} 在槽位字段之外构造 / 返回 OnlineHostSlot（槽位工厂）');
      }
    }

    // 建宿主的成员（函数体里构造宿主类）只许交给槽位字段：在槽位字段的初始化
    // 之外引用它，就是绕过槽位另建一份、不标在用的宿主。
    final Set<String> creators = <String>{
      for (final _MemberEntry m in all)
        if (hosts.any((String host) => callsNamed(m.node, host).isNotEmpty) ||
            nodesOf<MethodInvocation>(m.node).any(
              (MethodInvocation call) =>
                  call.methodName.name == 'createHost' &&
                  receiverOf(call) != null,
            ))
          m.name,
    };
    for (final _MemberEntry m in all) {
      if (creators.contains(m.name) || slots.contains(m.name)) continue;
      final Set<String> refs = <String>{
        for (final SimpleIdentifier id in nodesOf<SimpleIdentifier>(m.node))
          if (id.thisOrAncestorOfType<Comment>() == null) id.name,
      };
      for (final String creator in creators) {
        if (refs.contains(creator)) {
          offenders.add('${m.name} 绕过槽位直接用 $creator 建宿主');
        }
      }
    }

    // 后台检查（登记表与整张探针表）不得直接或间接经用户侧入口取宿主：那会把
    // 后台检查自己判成「在用」，扩展自动更新被它自己推迟。按 AppModel 成员算
    // 引用的传递闭包（第 4 轮复审：只看一层时，套一层私有辅助函数就绕过去了；
    // 探针表里的闭包经用户侧入口取宿主也没人查）。语法树里普通字符串字面量
    // （如 `label: 'mihonManager'`）没有标识符子节点，字符串插值里的表达式照常
    // 是语法树节点。
    final Map<String, List<AstNode>> memberNodes = <String, List<AstNode>>{};
    for (final _MemberEntry m in all) {
      (memberNodes[m.name] ??= <AstNode>[]).add(m.node);
    }
    for (final String root in backgroundRoots) {
      if (!memberNodes.containsKey(root)) {
        offenders.add('后台检查的根成员 $root 不见了');
      }
    }
    final Set<String> knownMembers = memberNodes.keys.toSet();
    Set<String> referencedBy(String name) => <String>{
      for (final AstNode node in memberNodes[name]!)
        ...memberIdentifiersIn(node, name, knownMembers),
    };
    // 广度优先，记下从哪个成员走到的，判红时给出整条路径。
    final Map<String, String?> via = <String, String?>{
      for (final String root in backgroundRoots)
        if (memberNodes.containsKey(root)) root: null,
    };
    final List<String> queue = via.keys.toList();
    while (queue.isNotEmpty) {
      final String name = queue.removeAt(0);
      if (realUseBoundaries.contains(name)) continue;
      for (final String next in referencedBy(name)) {
        if (via.containsKey(next)) continue;
        via[next] = name;
        queue.add(next);
      }
    }
    String pathTo(String name) {
      final List<String> path = <String>[name];
      for (String? at = via[name]; at != null; at = via[at]) {
        path.insert(0, at);
      }
      return path.join(' → ');
    }

    // 闭包里对槽位的引用按白名单反着判：只许读不标在用的那几个成员。调用
    // obtain()、撕取 `_slot.obtain`（如 `mihon: _mihonManagerSlot.obtain`）、
    // 换行断开的链式调用、把整个槽位传出去，都会经用户侧入口取宿主（第 5 轮复审：
    // 只认带括号的 `$slot.obtain()` 时撕取绕得过去）。
    for (final String name in via.keys) {
      // 槽位自己的声明（`_slot = OnlineHostSlot(...)`）不是取宿主。
      if (realUseBoundaries.contains(name) || slots.contains(name)) continue;
      for (final AstNode node in memberNodes[name]!) {
        for (final SimpleIdentifier id in nodesOf<SimpleIdentifier>(node)) {
          if (id.thisOrAncestorOfType<Comment>() != null) continue;
          if (!slots.contains(id.name)) continue;
          Expression expr = id;
          final AstNode? idParent = id.parent;
          if (idParent is PropertyAccess &&
              identical(idParent.propertyName, id)) {
            expr = idParent;
          } else if (idParent is PrefixedIdentifier &&
              identical(idParent.identifier, id)) {
            expr = idParent;
          }
          if (isAllowedSlotAccess(expr, backgroundSlotMembers)) continue;
          final String use = expr.parent?.toSource() ?? expr.toSource();
          offenders.add('后台检查经用户侧入口取宿主：${pathTo(name)} 引用 $use');
        }
      }
    }
    return offenders;
  }

  test('守卫自测：不标在用地拿到宿主的写法都判红', () {
    const String good = '''
  late final OnlineHostSlot<LnReaderManager> _lnSlot =
      OnlineHostSlot<LnReaderManager>(label: 'lnReaderManager', create: _create);
  LnReaderManager get lnReaderManager => _lnSlot.obtain();
  LnReaderManager _create() => LnReaderManager(
    rootDirectory: root,
    store: LnReaderStateStore(database),
    ensureImported: _importLegacyState,
    runtime: runtime,
    httpClientFactory: createClient,
  );
  Map<UpdateFeedKind, OnlineHostRegistration>
  get _extensionHostsForUpdateCheck => <UpdateFeedKind, OnlineHostRegistration>{
    UpdateFeedKind.novelExtension: _lnSlot.updateCheckRegistration(
      shouldCreate: _shouldCreate,
      prepareCreated: (LnReaderManager m) async => true,
    ),
  };
  Future<bool> _shouldCreate() async => autoUpdate;
  Future<void> _runExtensionProbe(OnlineHostRegistration r) async {
    final OnlineSourceHost<Object?, Object?>? host =
        await r.obtainForUpdateCheck();
  }
  Service service(Kind kind) => _serviceOn(kind, host: () => lnReaderManager);
  Service _serviceOn(Kind kind, {required LnReaderManager Function() host}) =>
      Service(host(), autoDownload: _enqueue);
  Future<void> _enqueue(Entry entry) => mangaDownloadService.enqueue(entry);
  DownloadService get mangaDownloadService =>
      DownloadService(serviceFor: service);
  void updateProbes() {
    final LnReaderManager? built = _lnSlot.peekUnmarked;
    schedule(<Kind, Probe>{
      Kind.chapter: () async {
        if (built == null) return;
        await runChapterProbe(
          serviceFor: (Kind k) => _serviceOn(k, host: () => built),
        );
      },
      for (final MapEntry<UpdateFeedKind, OnlineHostRegistration> e
          in _extensionHostsForUpdateCheck.entries)
        e.key: () => _runExtensionProbe(e.value),
    });
  }
''';
    const Set<String> hosts = <String>{'LnReaderManager'};
    expect(hostAccessOffenders(good, hosts), isEmpty);
    for (final String mutant in <String>[
      // 第 3 轮复审的变异：新入口拿已建的宿主、不标在用。
      '  LnReaderManager? get novelSourcesHost => _lnSlot.peekUnmarked;\n',
      // 用户侧入口借登记行的后台取法。
      '  Future<OnlineSourceHost<Object?, Object?>?> get mutantHost =>\n'
          '      _extensionHostsForUpdateCheck[UpdateFeedKind.novelExtension]!\n'
          '          .obtainForUpdateCheck();\n',
      // 登记表之外再产出一条登记行（拿它取宿主同样不标在用）。
      '  OnlineHostRegistration get _extra => _lnSlot.updateCheckRegistration(\n'
          '        shouldCreate: _shouldCreate, prepareCreated: _prepare);\n',
      // 绕过槽位直接建一份宿主（不标在用，也不归槽位管）。
      '  LnReaderManager get rawHost => _create();\n',
      // 绕过槽位，经受限能力的登记槽直接建一份宿主。
      '  MihonExtensionHost _createMihon() =>\n'
          '      mihonFeature.required.createHost(kind: kind);\n'
          '  MihonExtensionHost get rawMihon => _createMihon();\n',
      // 宿主装回裸 OwnedSlot（绕开 OnlineHostSlot）。
      '  late final OwnedSlot<LnReaderManager> _raw = OwnedSlot();\n',
      "  final _raw = OwnedSlot<LnReaderManager>('raw', (_) {});\n",
      // 第 6 轮复审的变异：可调用的槽位工厂（谁都能现建一个槽位再 obtain）。
      '  OnlineHostSlot<LnReaderManager> _lnSlotFor(String label) =>\n'
          '      OnlineHostSlot<LnReaderManager>(label: label, create: _create);\n',
      '  OnlineHostSlot<LnReaderManager> get _anotherSlot => _lnSlot;\n',
      // 用户侧现建槽位再 obtain（多建一份宿主）。
      '  LnReaderManager get viaNewSlot =>\n'
          "      OnlineHostSlot<LnReaderManager>(label: 'x', create: _create)\n"
          '          .obtain();\n',
    ]) {
      expect(
        hostAccessOffenders('$good$mutant', hosts),
        isNotEmpty,
        reason: mutant,
      );
    }
    // 同文件的 extension / 顶层函数也够得着私有槽位。
    for (final String outside in <String>[
      'extension Leak on Host {\n'
          '  LnReaderManager? get leak => _lnSlot.peekUnmarked;\n}\n',
      'LnReaderManager? leak(Host host) => host._lnSlot.peekUnmarked;\n',
      'LnReaderManager leak(Host host) => host._create();\n',
    ]) {
      const String inClass = 'class Host {\n$good}\n';
      expect(hostAccessOffenders(inClass, hosts), isEmpty);
      expect(
        hostAccessOffenders('$inClass$outside', hosts),
        isNotEmpty,
        reason: outside,
      );
    }
    // 后台检查直接或间接经用户侧入口取宿主（会把后台检查判成在用）。
    for (final (String from, String to, String extra) in <(String, String, String)>[
      // 登记表的条件直接取。
      (
        'async => autoUpdate;',
        'async => lnReaderManager.installed.isNotEmpty;',
        '',
      ),
      ('async => autoUpdate;', 'async => _lnSlot.obtain().isBuilt;', ''),
      // 藏在字符串插值里（字符串字面量只剥掉字面部分）。
      (
        'async => autoUpdate;',
        r"async => '${lnReaderManager.isBuilt}'.isEmpty;",
        '',
      ),
      // 第 4 轮复审的变异：经一层私有辅助函数取。
      (
        'async => autoUpdate;',
        'async => autoUpdate && _hasInstalled();',
        '  bool _hasInstalled() => lnReaderManager.installed.isNotEmpty;\n',
      ),
      // 经两层辅助函数、直接调槽位的 obtain()。
      (
        'async => autoUpdate;',
        'async => _outer();',
        '  bool _outer() => _inner();\n'
            '  bool _inner() => _lnSlot.obtain().installed.isNotEmpty;\n',
      ),
      // 第 5 轮复审的变异：撕取槽位的 obtain（不带括号，同样经用户侧取宿主）。
      ('host: () => built', 'host: _lnSlot.obtain', ''),
      // 槽位与 .obtain() 换行断开。
      (
        'async => autoUpdate;',
        'async => _lnSlot\n          .obtain()\n          .installed\n          .isNotEmpty;',
        '',
      ),
      // 把整个槽位传出去。
      ('host: () => built', 'host: () => _pick(_lnSlot)', ''),
      ('host: () => built', 'host: () => _pick(_lnSlot..isBuilt)', ''),
      // 第 6 轮复审的变异：后台闭包经槽位工厂现建槽位再 obtain。
      (
        'final LnReaderManager? built = _lnSlot.peekUnmarked;',
        "final LnReaderManager? built = _lnSlotFor('probe').obtain();",
        '  OnlineHostSlot<LnReaderManager> _lnSlotFor(String label) =>\n'
            '      OnlineHostSlot<LnReaderManager>(label: label, create: _create);\n',
      ),
      // 第 4 轮复审的变异：追更探针改回用户侧的服务入口。
      ('_serviceOn(k, host: () => built)', 'service(k)', ''),
      ('host: () => built', 'host: () => lnReaderManager', ''),
      // 探针直接拿用户侧 getter（视频新集探针换回 animeMihonManager 那类）。
      (
        'final LnReaderManager? built = _lnSlot.peekUnmarked;',
        'final LnReaderManager? built = lnReaderManager;',
        '',
      ),
    ]) {
      final String mutant = good.replaceFirst(from, to) + extra;
      expect(mutant, isNot(good), reason: '变异没替换上：$from');
      expect(hostAccessOffenders(mutant, hosts), isNotEmpty, reason: to);
    }
  });

  test('宿主只经 OnlineHostSlot 取，不标在用的取法只在白名单成员里', () {
    final Set<String> hosts = <String>{
      for (final SourceFile file in libSources())
        if (file.masked.contains('DirectInstallSourceHost') ||
            file.masked.contains('VerifiedInstallSourceHost'))
          ...hostClassNames(file.unit),
      // MihonManager 在公共代码里的中性类型（受限实现不进 iOS 包，见 mihon_feature.dart）。
      'MihonExtensionHost',
    };
    expect(hosts, contains('MihonManager'), reason: '没找到实现宿主契约的类');
    final String appModel = File(
      'lib/src/models/online_sources_host.dart',
    ).readAsStringSync();
    expect(hostAccessOffenders(appModel, hosts), isEmpty);
    // 白名单里的成员都还在（删掉 / 改名时一起收白名单，不留空条目）。
    final Set<String> names = <String>{
      for (final _MemberEntry m in parseHostMembers(appModel).$2) m.name,
    };
    for (final Set<String> allowed in unmarkedAccess.values) {
      expect(names.containsAll(allowed), isTrue, reason: '$allowed 有成员不在了');
    }
    // 在线源域服务（OnlineSourcesHost，F7 从 AppModel 拆出）与定义处之外：宿主不另开槽位，
    // 也不用不标在用的取法。
    for (final SourceFile file in libSources()) {
      final String path = file.path;
      if (path.endsWith('src/models/online_sources_host.dart') ||
          path.endsWith('src/media/online/host/online_host_usage.dart')) {
        continue;
      }
      final String source = file.masked;
      if (source.contains('OwnedSlot')) {
        final Set<String> bare = bareOwnedSlotHosts(file.unit, hosts);
        expect(
          bare,
          isEmpty,
          reason: '$path 把 ${bare.join(', ')} 装在裸 OwnedSlot 里',
        );
      }
      for (final String token in <String>[
        'OnlineHostSlot<',
        '.createHost(',
        ...unmarkedAccess.keys,
      ]) {
        expect(
          source.contains(token),
          isFalse,
          reason: '$path 用了 $token；宿主槽位与后台取法只在 OnlineSourcesHost',
        );
      }
    }
  });

  // ── ops：扩展层只经契约（整个 _OnlineCtl 类按成员白名单判） ──────────────
  //
  // 第 2 轮复审：listExtensions / installExtension 按 `kind == novel` 分两支。第 3 轮
  // 复审：守卫只扫路由处理函数自己的函数体，把分支挪进辅助函数（`_isNovelMut`）
  // 就绿了。现在反过来：整个类里禁用按 kind 分支 / 直取或认具体宿主的写法，只给
  // 基础设施与 BUG-5694 登记的源层成员开白名单，多少层辅助函数都扫得到。

  /// 按 kind 分支、直取具体宿主、认具体宿主类型的写法。
  const List<String> hostBranchTokens = <String>[
    'OnlineSourceKind.novel',
    'OnlineSourceKind.manga',
    'OnlineSourceKind.anime',
    '_novel.',
    'novelSourceHost',
    '_mihon(',
    'MihonManager',
    'LnReaderManager',
    'mihonManager',
    'lnReaderManager',
  ];

  /// 允许 [hostBranchTokens] 的 _OnlineCtl 基础设施成员。按 kind 的可用性门已迁成
  /// 路由声明（类外的 `_onlineKindAvailability`），类里不再有 `_requireKind`。
  const Set<String> kindInfrastructure = <String>{'_kind', '_mihon', '_host'};

  /// 源层（`/api/admin/sources` 一组）的双分支，BUG-5694 遗留；修掉时一起删。
  const Set<String> bug5694SourceLayer = <String>{
    'listSources',
    '_mihonSourceRow',
    '_mihonSourceRowAny',
    '_mihonContext',
    'searchSource',
    '_mihonSession',
    '_fetchManga',
    '_fetchAnime',
    'getWork',
    'addWork',
    'downloadWork',
    'setSourceSettings',
    '_requireMihonPreferences',
    'listPreferences',
    'setPreference',
    'clearSourceData',
    'listFilters',
    'browseSource',
  };

  ClassDeclaration? onlineCtlClass(CompilationUnit unit) {
    for (final CompilationUnitMember m in unit.declarations) {
      if (m is ClassDeclaration && m.namePart.typeName.lexeme == '_OnlineCtl') {
        return m;
      }
    }
    return null;
  }

  /// [routes] 里 `class _OnlineCtl` 中不在白名单却用了分支写法的成员。
  List<String> opsBranchOffenders(String routes) {
    final CompilationUnit unit = parseString(
      content: routes,
      throwIfDiagnostics: false,
    ).unit;
    final ClassDeclaration? ctl = onlineCtlClass(unit);
    if (ctl == null) return const <String>['class _OnlineCtl 不见了'];
    return <String>[
      for (final _MemberEntry m in membersOfClass(ctl))
        if (!kindInfrastructure.contains(m.name) &&
            !bug5694SourceLayer.contains(m.name))
          for (final String token in hostBranchTokens)
            if (m.memberNode.toSource().contains(token)) '${m.name}: $token',
    ];
  }

  test('守卫自测：扩展层成员（含辅助函数）按 kind / 具体宿主分支都判红', () {
    const String good = '''
class _OnlineCtl {
  OnlineSourceKind _kind(CtlCall call) => OnlineSourceKind.values.byName('x');
  Future<OnlineSourceHost<Object?, Object?>> _host(OnlineSourceKind kind) async =>
      switch (kind) {
        OnlineSourceKind.novel => await _lnReader(),
        OnlineSourceKind.manga || OnlineSourceKind.anime => await _mihon(kind),
      };
  Future<Object?> setExtensionEnabled(CtlCall call) async {
    final OnlineSourceHost<Object?, Object?> host = await _host(_kind(call));
    return null;
  }
}
''';
    expect(opsBranchOffenders(good), isEmpty);
    for (final String mutant in <String>[
      // 第 3 轮复审的变异：分支挪进辅助函数。
      '  bool _isNovelMut(OnlineSourceKind k) => k == OnlineSourceKind.novel;\n',
      '  Future<Object?> listRepos(CtlCall call) async {\n'
          '    if (_kind(call) == OnlineSourceKind.anime) return null;\n'
          '    return null;\n'
          '  }\n',
      // 认具体宿主类型（不看 kind 也是两支）。
      '  String? _error(Object host) =>\n'
          '      host is MihonManager ? host.error : null;\n',
      '  Object _direct() => appModel.onlineSourcesHost.lnReaderManager;\n',
    ]) {
      expect(
        opsBranchOffenders(
          good.replaceFirst(
            'class _OnlineCtl {\n',
            'class _OnlineCtl {\n$mutant',
          ),
        ),
        isNotEmpty,
        reason: mutant,
      );
    }
  });

  test('ops _OnlineCtl 里只有基础设施与 BUG-5694 源层成员按 kind / 具体宿主分支', () {
    final String routes = File(
      'lib/src/ops/ctl_online_routes.dart',
    ).readAsStringSync();
    expect(
      opsBranchOffenders(routes),
      isEmpty,
      reason: '扩展层 ops 只调 OnlineSourceHost 契约',
    );
    final CompilationUnit routesUnit = parseString(
      content: routes,
      throwIfDiagnostics: false,
    ).unit;
    final ClassDeclaration? ctl = onlineCtlClass(routesUnit);
    expect(ctl, isNotNull, reason: 'class _OnlineCtl 不见了');
    // 白名单里的成员都还在：BUG-5694 修掉、成员删了时这里红，提醒一起收白名单。
    final Set<String> names = <String>{
      for (final _MemberEntry m in membersOfClass(ctl!)) m.name,
    };
    expect(
      <String>{...kindInfrastructure, ...bug5694SourceLayer}.difference(names),
      isEmpty,
    );
    // 扩展路由（/api/admin/extensions 下）的处理函数一个都不在源层白名单里。
    // 处理函数后面可以跟命名参数（门声明）；每条扩展路由都必须认出处理函数——
    // 路由写法变了认不出时按数量对不上判红，不静默少查。
    final List<String> extensionHandlers = <String>[];
    for (final MethodInvocation call in nodesOf<MethodInvocation>(routesUnit)) {
      final Expression? recv = receiverOf(call);
      if (recv is! SimpleIdentifier || recv.name != 'CtlRoute') continue;
      final NodeList<Argument> args = call.argumentList.arguments;
      if (args.length < 2 ||
          args[0] is NamedArgument ||
          args[1] is NamedArgument) {
        continue;
      }
      final String? routePath = literalStringValue(args[0].argumentExpression);
      if (routePath == null || !routePath.startsWith('/api/admin/extensions')) {
        continue;
      }
      final Expression handlerArg = args[1].argumentExpression;
      if (handlerArg is PrefixedIdentifier && handlerArg.prefix.name == 'ctl') {
        extensionHandlers.add(handlerArg.identifier.name);
      } else if (handlerArg is PropertyAccess) {
        final Expression? hRecv = receiverOf(handlerArg);
        if (hRecv is SimpleIdentifier && hRecv.name == 'ctl') {
          extensionHandlers.add(handlerArg.propertyName.name);
        }
      }
    }
    int extensionRouteLiterals = 0;
    for (final StringLiteral lit in nodesOf<StringLiteral>(routesUnit)) {
      if (lit.parent is AdjacentStrings) continue;
      if (leadingText(lit).startsWith('/api/admin/extensions')) {
        extensionRouteLiterals++;
      }
    }
    expect(extensionHandlers, isNotEmpty, reason: '扩展路由不见了');
    expect(
      extensionHandlers,
      hasLength(extensionRouteLiterals),
      reason: '有扩展路由的处理函数没认出来（路由写法变了？）',
    );
    expect(extensionHandlers.where(bug5694SourceLayer.contains), isEmpty);
  });
}
