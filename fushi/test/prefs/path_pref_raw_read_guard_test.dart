// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/media_pref_keys.dart';

import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';

/// 路径类偏好键（`PrefKey.pathShape`，第 3 批 D2）在库里存逻辑路径文本（`fushi-root://…`），
/// 只有连接的 [PrefsCore] 在读出时换回本机路径。`FushiDatabase` 的低层偏好读口
/// （`getPref` / `getPrefsByPrefix` / `getAllPrefs` / `watchPref*`……）交的是库内形态。
///
/// 字体库曾经直接 `database.getPref(<font_catalog>)`：每个保存过的字体路径都是逻辑路径，
/// `File(path).existsSync()` 恒假，字体库显示「无法加载此字体」、删字体删不掉文件、
/// 浏览器扩展与字体同步列不出文件（阅读器经 PrefsCore 读，所以照常渲染）。
///
/// 本守卫钉住：产品代码里经数据库接收者调用低层读口、键里点名了路径类偏好键的地方，只能
/// 是下面登记了理由的「本就要库内形态」的少数（根定义、同步 / 备份搬运）。
///
/// 低层读口的名单从 `FushiDatabase` 声明处的 `@rawPref*Access` 标记派生（不手写成员名）；
/// 路径类键的全集从 [kFushiPrefRegistry.pathKeys] 派生，再从源码里把值等于这些键名的常量、
/// 用它们声明的 `PrefKey` 收成标识符。
///
/// Tests run with CWD = `fushi/`.
const Map<String, String> _allowedRawPathReads = <String, String>{
  // 根定义（RootDefinitionShape）本身就是登记根的输入，读库内形态是定义。
  '../packages/fushi_core/lib/src/database/stored_path_roots.dart':
      '下载根是根定义，按库内形态登记',
};

const Set<String> _rawPrefAnnotations = <String>{
  'rawPrefAccess',
  'rawPrefPrefixAccess',
  'rawPrefOpaqueAccess',
};

/// `FushiDatabase` 的声明文件（库本体 + part）：低层读口在这里声明，也只在这里允许直接读。
bool _isDatabaseDeclaration(String path) =>
    path.startsWith('../packages/fushi_core/lib/src/database/database');

/// 整表 / 整行搬运库内形态才是正确形态的代码：备份、迁移、设置同步。
bool _isStoredFormCarrier(String path) =>
    path.contains('/backup') ||
    path.contains('/migration') ||
    path.endsWith('/settings_sync.dart');

bool _hasRawPrefAnnotation(NodeList<Annotation> metadata) =>
    metadata.any((Annotation a) => _rawPrefAnnotations.contains(a.name.name));

class _RawReaderVisitor extends RecursiveAstVisitor<void> {
  final Set<String> names = <String>{};

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (_hasRawPrefAnnotation(node.metadata)) {
      names.add(node.name.lexeme);
    }
    super.visitMethodDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (_hasRawPrefAnnotation(node.metadata)) {
      names.add(node.name.lexeme);
    }
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitFieldDeclaration(FieldDeclaration node) {
    if (_hasRawPrefAnnotation(node.metadata)) {
      for (final VariableDeclaration v in node.fields.variables) {
        names.add(v.name.lexeme);
      }
    }
    super.visitFieldDeclaration(node);
  }

  @override
  void visitTopLevelVariableDeclaration(TopLevelVariableDeclaration node) {
    if (_hasRawPrefAnnotation(node.metadata)) {
      for (final VariableDeclaration v in node.variables.variables) {
        names.add(v.name.lexeme);
      }
    }
    super.visitTopLevelVariableDeclaration(node);
  }
}

/// `FushiDatabase` 上带标记的低层读口名（从声明处 AST 派生）。
Set<String> _rawDatabaseReaders() {
  final _RawReaderVisitor visitor = _RawReaderVisitor();
  for (final SourceFile f in dartSourcesUnder(
    '../packages/fushi_core/lib/src/database',
  )) {
    if (!_isDatabaseDeclaration(f.path)) continue;
    parseString(
      content: f.text,
      throwIfDiagnostics: false,
    ).unit.accept(visitor);
  }
  return visitor.names;
}

/// 路径类偏好键的键名：全名，阅读器命名空间的键再加短键。
Set<String> _pathKeyNames() {
  final String readerPrefix = dbSourcePrefKey(kReaderSourcePersistedKey, '');
  return <String>{
    for (final PrefKey<Object?> key in kFushiPrefRegistry.pathKeys) ...<String>[
      key.name,
      if (key.name.startsWith(readerPrefix))
        key.name.substring(readerPrefix.length),
    ],
  };
}

class _ConstStringVisitor extends RecursiveAstVisitor<void> {
  _ConstStringVisitor(this.keyNames, this.ids);

  final Set<String> keyNames;
  final Set<String> ids;

  @override
  void visitVariableDeclarationList(VariableDeclarationList node) {
    if (node.isConst) {
      for (final VariableDeclaration v in node.variables) {
        final Expression? init = v.initializer;
        if (init is SimpleStringLiteral && keyNames.contains(init.value)) {
          ids.add(v.name.lexeme);
        }
      }
    }
    super.visitVariableDeclarationList(node);
  }
}

String? _trailingIdentifier(Expression? expr) {
  if (expr is SimpleIdentifier) return expr.name;
  if (expr is PrefixedIdentifier) return expr.identifier.name;
  if (expr is PropertyAccess) return expr.propertyName.name;
  return null;
}

bool _isPrefKeyConstruction(Expression? init, Set<String> ids) {
  if (init is InstanceCreationExpression) {
    if (init.constructorName.type.name.lexeme != 'PrefKey') return false;
    final NodeList<Argument> args = init.argumentList.arguments;
    if (args.isEmpty) return false;
    final String? ref = _trailingIdentifier(args.first.argumentExpression);
    return ref != null && ids.contains(ref);
  }
  if (init is MethodInvocation) {
    final Expression? target = init.target;
    final bool isPrefKey =
        (target == null && init.methodName.name == 'PrefKey') ||
        (target is SimpleIdentifier && target.name == 'PrefKey');
    if (!isPrefKey) return false;
    final NodeList<Argument> args = init.argumentList.arguments;
    if (args.isEmpty) return false;
    final String? ref = _trailingIdentifier(args.first.argumentExpression);
    return ref != null && ids.contains(ref);
  }
  return false;
}

class _PrefKeyDeclVisitor extends RecursiveAstVisitor<void> {
  _PrefKeyDeclVisitor(this.ids);

  final Set<String> ids;

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    if (_isPrefKeyConstruction(node.initializer, ids)) {
      ids.add(node.name.lexeme);
    }
    super.visitVariableDeclaration(node);
  }
}

/// 点名路径类键的标识符：值是这些键名的字符串常量、用它们声明的 `PrefKey`，加上按用途 /
/// 整组取字体键的入口。
Set<String> _pathKeyIdentifiers(
  List<SourceFile> sources,
  Set<String> keyNames,
) {
  final Set<String> ids = <String>{
    'fontKeyForTarget',
    'fontPersistenceKeys',
    'fontPathPersistenceKeys',
  };
  for (final SourceFile f in sources) {
    if (!keyNames.any(f.text.contains)) continue;
    parseString(
      content: f.text,
      throwIfDiagnostics: false,
    ).unit.accept(_ConstStringVisitor(keyNames, ids));
  }
  for (final SourceFile f in sources) {
    if (!f.text.contains('PrefKey') || !ids.any(f.text.contains)) continue;
    parseString(
      content: f.text,
      throwIfDiagnostics: false,
    ).unit.accept(_PrefKeyDeclVisitor(ids));
  }
  return ids;
}

bool _isDatabaseReceiver(Expression? target) {
  final String? name = _trailingIdentifier(target);
  if (name == null) return false;
  return name.endsWith('db') ||
      name.endsWith('Db') ||
      name.endsWith('database') ||
      name.endsWith('Database');
}

class _ArgKeyFinder extends RecursiveAstVisitor<void> {
  _ArgKeyFinder(this.keyNames, this.identifiers);

  final Set<String> keyNames;
  final Set<String> identifiers;
  bool found = false;

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    if (keyNames.contains(node.value)) {
      found = true;
      return;
    }
    super.visitSimpleStringLiteral(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (identifiers.contains(node.name)) {
      found = true;
      return;
    }
    super.visitSimpleIdentifier(node);
  }
}

class _RawPathReadVisitor extends RecursiveAstVisitor<void> {
  _RawPathReadVisitor({
    required this.unit,
    required this.readers,
    required this.keyNames,
    required this.identifiers,
  });

  final CompilationUnit unit;
  final Set<String> readers;
  final Set<String> keyNames;
  final Set<String> identifiers;
  final List<int> lines = <int>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (readers.contains(node.methodName.name) &&
        _isDatabaseReceiver(node.target)) {
      final _ArgKeyFinder finder = _ArgKeyFinder(keyNames, identifiers);
      node.argumentList.accept(finder);
      if (finder.found) {
        lines.add(unit.lineInfo.getLocation(node.offset).lineNumber);
      }
    }
    super.visitMethodInvocation(node);
  }
}

/// [source] 里经数据库接收者调 [readers]、实参点名了路径类键的位置（行号）。
List<int> rawPathReadLines(
  String source, {
  required Set<String> readers,
  required Set<String> keyNames,
  required Set<String> identifiers,
}) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _RawPathReadVisitor visitor = _RawPathReadVisitor(
    unit: unit,
    readers: readers,
    keyNames: keyNames,
    identifiers: identifiers,
  );
  unit.accept(visitor);
  return visitor.lines;
}

void main() {
  final List<SourceFile> sources = productDartSources();
  final Set<String> readers = _rawDatabaseReaders();
  final Set<String> keyNames = _pathKeyNames();
  final Set<String> identifiers = _pathKeyIdentifiers(sources, keyNames);

  test('派生出的名单不空（扫空 = 守卫失效）', () {
    expect(
      readers,
      containsAll(<String>['getPref', 'getPrefsByPrefix', 'getAllPrefs']),
    );
    expect(
      keyNames,
      containsAll(<String>['font_catalog', 'custom_fonts', 'local_audio_dbs']),
    );
    expect(
      identifiers,
      containsAll(<String>['fontCatalogKey', 'fontKeyBody', 'fontKeySrsCard']),
    );
  });

  test('守卫认得出旧字体库的直读写法（正向对照）', () {
    const String legacy = '''
Future<void> read(FushiDatabase database) async {
  final String? catalogJson = await database.getPref(
    _readerPrefKey(ReaderSettings.fontCatalogKey),
  );
  final String? other = await appModel.database.getPref('local_audio_dbs');
  final String? fine = await database.getPref('active_profile_id');
}
''';
    expect(
      rawPathReadLines(
        legacy,
        readers: readers,
        keyNames: keyNames,
        identifiers: identifiers,
      ),
      <int>[2, 5],
    );
  });

  test('路径类偏好不经数据库低层读口按键直读（除登记的库内形态读者）', () {
    final List<String> offenders = <String>[];
    final Set<String> hitAllowed = <String>{};
    for (final SourceFile f in sources) {
      if (_isDatabaseDeclaration(f.path) || _isStoredFormCarrier(f.path)) {
        continue;
      }
      if (!readers.any(f.text.contains)) continue;
      final List<int> lines = rawPathReadLines(
        f.text,
        readers: readers,
        keyNames: keyNames,
        identifiers: identifiers,
      );
      if (lines.isEmpty) continue;
      if (_allowedRawPathReads.containsKey(f.path)) {
        hitAllowed.add(f.path);
        continue;
      }
      offenders.addAll(lines.map((int l) => '${f.path}:$l'));
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '路径类偏好在库里是逻辑路径：经 PrefsCore（ReaderSettings / '
          'PreferencesRepository / appPrefsCore）读，或手里已有库内文本时用 '
          'FushiDatabase.localPrefValue 换算',
    );
    // 登记项过期（那处读已经不在）就删掉登记，名单只减不增。
    expect(hitAllowed, _allowedRawPathReads.keys.toSet());
    for (final String path in _allowedRawPathReads.keys) {
      expect(File(path).existsSync(), isTrue, reason: path);
    }
  });
}
