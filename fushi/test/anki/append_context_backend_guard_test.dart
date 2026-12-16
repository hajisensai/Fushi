import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';

/// 反馈 u1ikGj0ams：点已有卡是「覆写」还是「追加语境」按笔记类型记在设置里
/// （`AnkiSettings.appendsContextFor`），由**每个**能改已有卡的后端在 `updateMinedNote`
/// 里执行——查词弹窗直接点 ✓、覆写对话框、各宿主页的覆写入口都落到那里。
///
/// 这里钉住「后端一个都不漏」：凡是读「覆写哪些字段」（`overwriteFieldsFor`）来改
/// 已有卡的实现，都必须同时读追加语境开关，并且用同一个 `planAppendContext` 找槽
/// （不各写一份槽判定）。新加一个后端只接了覆写、没接追加语境，这里就红——否则用户
/// 选了「追加语境」，在那个后端上点 ✓ 仍会把原卡覆盖掉。
void main() {
  /// 定义 / 展示这两个设置的文件：不是「改已有卡」的实现。
  const Set<String> notBackends = <String>{
    'packages/fushi_anki/lib/src/anki_models.dart',
    'fushi/lib/src/anki/anki_overwrite_fields_selector.dart',
  };

  final Directory repo = Directory.current.parent;

  /// 语料路径（相对 `fushi/`：`lib/...`、`../packages/...`）→ 仓库根相对路径。
  String repoRelative(SourceFile f) =>
      f.path.startsWith('../') ? f.path.substring(3) : 'fushi/${f.path}';

  test('读「覆写哪些字段」改已有卡的后端都接了追加语境，且共用 planAppendContext', () {
    // app 的 lib 与各包的 lib（扫描面声明在 product_source_roots.dart）；注释已掩掉。
    final List<String> backends = <String>[];
    final List<String> missing = <String>[];
    for (final SourceFile file in productDartSources()) {
      final String path = repoRelative(file);
      if (notBackends.contains(path)) continue;
      final String text = file.masked;
      if (!text.contains('.overwriteFieldsFor(')) continue;
      backends.add(path);
      if (!text.contains('.appendsContextFor(') ||
          !text.contains('planAppendContext(')) {
        missing.add(path);
      }
    }
    expect(
      backends,
      hasLength(greaterThanOrEqualTo(3)),
      reason: 'AnkiConnect / AnkiDroid / Fushi 复习三个后端都该被扫到；扫不到说明守卫失效',
    );
    expect(
      missing,
      isEmpty,
      reason:
          '这些后端按「覆写哪些字段」改已有卡，却没读 appendsContextFor / 没用 '
          'planAppendContext：用户选了「追加语境」在它上面仍会覆盖原卡',
    );
  });

  test('追加语境的每个错误码都有本地化文案', () {
    final String mapper = File(
      '${repo.path}/fushi/lib/src/utils/misc/error_log_service.dart',
    ).readAsStringSync();
    final _StaticFieldNames fields = _StaticFieldNames();
    DartSource.file(
      '../packages/fushi_anki/lib/src/anki_models.dart',
    ).typeDeclaration('AnkiErrorCode').accept(fields);
    final List<String> codes = <String>[
      for (final String name in fields.names)
        if (name.startsWith('appendContext')) name,
    ];
    expect(codes, hasLength(greaterThanOrEqualTo(3)));
    for (final String code in codes) {
      expect(
        mapper.contains('case AnkiErrorCode.$code:'),
        isTrue,
        reason: 'AnkiErrorCode.$code 没有接进 error_log_service 的文案映射',
      );
    }
  });
}

/// 类型声明里全部静态字段的名字（按语法树，源码顺序）。
class _StaticFieldNames extends RecursiveAstVisitor<void> {
  final List<String> names = <String>[];

  @override
  void visitFieldDeclaration(FieldDeclaration node) {
    if (node.isStatic) {
      for (final VariableDeclaration v in node.fields.variables) {
        names.add(v.name.lexeme);
      }
    }
    super.visitFieldDeclaration(node);
  }
}
