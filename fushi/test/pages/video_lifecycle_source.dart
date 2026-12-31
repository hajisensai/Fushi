import 'package:analyzer/dart/ast/ast.dart';

import '../helpers/dart_decl_ast.dart';
import 'video_fushi_page_source_corpus.dart';

/// 同一份生命周期 switch 由后台暂停和解码刷新两组守卫共用。
class VideoLifecycleSource {
  final DartSource _page = DartSource.files(videoFushiPageFiles());

  FunctionBody body(String name) =>
      _page.body(name, owner: '_VideoFushiPageState');

  late final SwitchStatement _states =
      nodesOf<SwitchStatement>(body('didChangeAppLifecycleState')).singleWhere(
        (SwitchStatement node) => node.expression.toSource() == 'state',
      );

  /// 连续空标签共享下一段非空语句，不能把 paused 当成空分支。
  List<Statement> branch(String state) {
    bool matched = false;
    for (final SwitchMember member in _states.members) {
      if (member is SwitchPatternCase &&
          member.guardedPattern.toSource() == 'AppLifecycleState.$state') {
        matched = true;
      }
      if (matched && member.statements.isNotEmpty) return member.statements;
    }
    throw StateError('未找到 AppLifecycleState.$state 对应的执行分支');
  }
}
