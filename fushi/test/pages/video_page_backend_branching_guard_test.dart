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
/// - **只减不增的存量**（H7 第二步，BUG-5839）：页面里仍按后端类型
///   分支的几类写法。每类的数目必须恰好等于下面的基线：新增一处就红（新代码不许再问后端
///   类型）；收掉一处也红，提醒把基线一起调低，最终各类都到 0 后改成清零守卫。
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

  /// `_backend.<member>` 出现的次数。
  int backendMember(DartSource src, Set<String> members) => all<Expression>(
    src,
  ).where((Expression e) => isBackendMember(e, members)).length;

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

  test('按后端类型分支的存量只减不增（H7 第二步清零）', () {
    final DartSource src = page();
    // 基线（2026-12-04，PR #4878）。收掉一处就把对应数字调低；新增一处不许调高。
    // H7 第二步网页档（第 5 批 h7-s2）：「是不是网页档」的 38 处与伸手拿站点会话的 30 处
    // 收进画面来源 driver（`_VideoPlaybackDriver`：本机播放器 / `_WebVideoPlaybackController`），
    // 后端上的 `rendersInWebPage` / `webSession` 一并删掉——再写就编不过，不必再数。
    // H7 第三步（第 6 批 h7-s3）：本机播放器 driver 按后端拆成本地 / 远端流 / 流式原盘
    // 三份，字幕路线以外的远端 / 原盘决策收进 driver；剩下的在 `subtitle.part.dart` 与遥控
    // 字幕命令（`playback_remote.part.dart`），随远端字幕来源对象收。
    const Map<String, int> baseline = <String, int>{
      'remoteNullCheck': 35,
      'remoteHandle': 25,
      'remoteDiscHandle': 5,
    };
    final Map<String, int> actual = <String, int>{
      'remoteNullCheck': all<BinaryExpression>(src)
          .where(
            (BinaryExpression b) =>
                (b.operator.lexeme == '==' || b.operator.lexeme == '!=') &&
                isBackend(b.leftOperand, 'remote') &&
                b.rightOperand is NullLiteral,
          )
          .length,
      'remoteHandle': remoteMember(src, <String>{
        'client',
        'info',
        'handedOverInfo',
      }),
      'remoteDiscHandle': backendMember(src, <String>{'remoteDisc'}),
    };
    expect(
      actual,
      baseline,
      reason:
          '多了：新代码不许再问「现在是哪种后端」，把决策写进 VideoPlaybackBackend；'
          '少了：把本测试的基线调到实际值（只许调低）。',
    );
  });
}
