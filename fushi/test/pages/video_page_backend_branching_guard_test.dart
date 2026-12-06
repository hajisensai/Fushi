// tests-for-changes: fushi/lib/src/pages/implementations/video_fushi/*

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

/// 架构重构 H7：播放页不按「现在是哪种后端」分支（`VideoPlaybackBackend`）。
///
/// 两层：
/// - **清零的写法**（出现即红）：伸手拿来源客户端做能力类型判断、按「客户端是不是调用方
///   交进来的」判断后端子形态。能力一律经 `_backend.capability<T>()` 取，按后端不同的
///   决策（收藏来源身份、入库流判定、封面取图器……）是后端上的方法。
/// - **按后端类型分支**（H7 第二 / 三步，BUG-5839 结案后零容忍）：问 `_backend.remote`
///   是不是 null、伸手拿 `_backend.remote` 的客户端 / 条目、伸手拿 `_backend.remote` /
///   `_backend.remoteDisc` 句柄，出现即红，按 `文件:行` 报。
///
/// 判据按语法树（`package:analyzer` 解析页面主壳与各 `part`）：注释不是 AST 节点，字符串里
/// 的同名文本也不是成员访问，都不会被数进来。
void main() {
  const String pageDir = 'lib/src/pages/implementations';

  List<String> pageFiles() {
    final List<String> files = <String>[
      '$pageDir/video_fushi_page.dart',
      for (final File f in Directory(
        '$pageDir/video_fushi',
      ).listSync().whereType<File>())
        if (f.path.endsWith('.part.dart')) f.path,
    ];
    expect(files.length, greaterThan(20), reason: '播放页 part 文件没找到');
    return files;
  }

  DartSource page() => DartSource.files(pageFiles());

  List<T> all<T extends AstNode>(DartSource src) => <T>[
    for (final CompilationUnit unit in src.units) ...nodesOf<T>(unit),
  ];

  /// [e] 是页面的后端字段本身：`_backend`，或 part 里辅助类经宿主取的 `_state._backend`。
  bool isBackendField(Expression? e) => switch (e) {
    SimpleIdentifier(:final String name) => name == '_backend',
    PrefixedIdentifier(:final SimpleIdentifier identifier) =>
      identifier.name == '_backend',
    PropertyAccess(:final SimpleIdentifier propertyName) =>
      propertyName.name == '_backend',
    _ => false,
  };

  /// [e] 是 `_backend.<m>`（m 在 [members] 里；`_state._backend.<m>` 同样算）。
  bool isBackendMember(Expression? e, Set<String> members) => switch (e) {
    PrefixedIdentifier(
      :final SimpleIdentifier prefix,
      :final SimpleIdentifier identifier,
    ) =>
      prefix.name == '_backend' && members.contains(identifier.name),
    PropertyAccess(:final SimpleIdentifier propertyName) =>
      members.contains(propertyName.name) && isBackendField(receiverOf(e)),
    _ => false,
  };

  /// [e] 去掉后缀 `!` 之后是 `_backend.<member>`。
  bool isBackend(Expression? e, String member) {
    Expression? cur = e;
    while (cur is PostfixExpression && cur.operator.lexeme == '!') {
      cur = cur.operand;
    }
    return isBackendMember(cur, <String>{member});
  }

  /// 接收者是 `_backend.remote`（可带 `?.` / `!`）、成员名在 [names] 里的属性访问。
  int remoteMember(DartSource src, Set<String> names) =>
      all<PropertyAccess>(src)
          .where(
            (PropertyAccess a) =>
                names.contains(a.propertyName.name) &&
                isBackend(receiverOf(a), 'remote'),
          )
          .length;

  test('页面不伸手拿来源客户端做能力判断，不问客户端是不是交进来的', () {
    final DartSource src = page();
    final Map<String, int> banned = <String, int>{
      '对后端客户端做类型判断（改用 _backend.capability<T>()）': all<IsExpression>(src).where((
        IsExpression e,
      ) {
        final Expression x = e.expression;
        return x is PropertyAccess &&
            x.propertyName.name == 'client' &&
            isBackend(receiverOf(x), 'remote');
      }).length,
      '把后端客户端退成 Object 再做类型判断（改用 _backend.capability<T>()）':
          all<VariableDeclarationList>(src)
              .where(
                (VariableDeclarationList l) =>
                    l.type?.toSource() == 'Object?' &&
                    l.variables.any(
                      (VariableDeclaration v) =>
                          v.initializer != null &&
                          v.initializer!.toSource().startsWith(
                            '_backend.remote',
                          ),
                    ),
              )
              .length,
      '对后端客户端 switch 类型（改用 _backend.capability<T>()）':
          <Expression>[
                for (final SwitchStatement s in all<SwitchStatement>(src))
                  s.expression,
                for (final SwitchExpression s in all<SwitchExpression>(src))
                  s.expression,
              ]
              .where(
                (Expression e) => e.toSource().startsWith('_backend.remote'),
              )
              .length,
      '按客户端是不是调用方交进来的判断后端子形态（改用后端上的决策方法）': remoteMember(src, <String>{
        'handedOver',
        'handedOverClient',
      }),
      '页面自己按客户端挑封面取图器（改用 _backend.capability<RemoteCoverFetcher>()）':
          <Expression>[
            for (final CompilationUnit unit in src.units)
              ...callsNamed(unit, 'remoteCoverFetcherFor'),
          ].length,
    };
    for (final MapEntry<String, int> entry in banned.entries) {
      expect(entry.value, 0, reason: entry.key);
    }
  });

  test('页面不问播放器是不是网页档（H7 第三步：并入 driver）', () {
    // 网页档控制器自己（web_source.part.dart）核对页面播放器是不是它那只，不算页面分支；
    // 测试钩子 debugIsWebBackend 如实报告播放器状态，也不算。
    final DartSource src = DartSource.files(<String>[
      for (final String f in pageFiles())
        if (!f.replaceAll(r'\', '/').endsWith('/web_source.part.dart')) f,
    ]);
    final List<String> hits = <String>[
      for (final SimpleIdentifier id in all<SimpleIdentifier>(src))
        if (id.name == 'isWebBackend' &&
            (id.parent is PropertyAccess || id.parent is PrefixedIdentifier) &&
            id.thisOrAncestorOfType<MethodDeclaration>()?.name.lexeme !=
                'debugIsWebBackend')
          id.parent!.toSource(),
    ];
    expect(
      hits,
      isEmpty,
      reason:
          '按来源不同的门控（快捷键、右键菜单、拖动即 seek、制卡音量刻度、截图文件名……）'
          '问 _driver（_VideoPlaybackDriver），不问 controller.isWebBackend',
    );
  });

  test('页面不按后端类型分支（H7 清零：字幕路线 / 画面来源 driver 回答）', () {
    // 第 4 批（PR #4878）起按基线只减不增：`remoteNullCheck` 59、`remoteHandle` 34、
    // 网页档 / 原盘句柄 41。第 5 批 h7-s2 把网页档收进画面来源 driver（后端上的
    // `rendersInWebPage` / `webSession` 删除），第 6 批 h7-s3 把本机播放器 driver 按后端
    // 拆三份，h7-s4 把字幕路线收成 `_VideoSubtitleRoute`、远端 host 字幕端点收成后端的
    // `VideoSubtitleSourceProvider`——三类全部到 0，改成出现即红（BUG-5839 结案）。
    final List<String> hits = <String>[];
    for (final String path in pageFiles()) {
      final DartSource src = DartSource.file(path);
      final String file = path.replaceAll(r'\', '/').split('/').last;
      void report(String kind, AstNode node) {
        final CompilationUnit unit = node.root as CompilationUnit;
        final int line = unit.lineInfo.getLocation(node.offset).lineNumber;
        hits.add('$file:$line $kind `${node.toSource()}`');
      }

      for (final BinaryExpression b in all<BinaryExpression>(src)) {
        if ((b.operator.lexeme == '==' || b.operator.lexeme == '!=') &&
            isBackend(b.leftOperand, 'remote') &&
            b.rightOperand is NullLiteral) {
          report('remoteNullCheck', b);
        }
      }
      for (final PropertyAccess a in all<PropertyAccess>(src)) {
        if (<String>{
              'client',
              'info',
              'handedOverInfo',
            }.contains(a.propertyName.name) &&
            isBackend(receiverOf(a), 'remote')) {
          report('remoteHandle', a);
        }
      }
      for (final Expression e in all<Expression>(src)) {
        if (isBackendMember(e, <String>{'remote', 'remoteDisc'})) {
          report('backendHandle', e);
        }
      }
    }
    expect(
      hits,
      isEmpty,
      reason:
          '播放页不问「现在是哪种后端」：画面来源的决策问 _driver（_VideoPlaybackDriver），'
          '字幕路线问 _driver.subtitleRoute（_VideoSubtitleRoute），远端 host 字幕端点经后端的 '
          'VideoSubtitleSourceProvider，能力经 _backend.capability<T>()。',
    );
  });
}
