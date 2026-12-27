import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

/// [scope] 里 `_字段 = 值` 赋值的左侧字段名。
Set<String> _assignedFields(AstNode scope) => <String>{
  for (final AssignmentExpression a in nodesOf<AssignmentExpression>(scope))
    if (a.operator.lexeme == '=')
      if (a.leftHandSide case SimpleIdentifier(
        :final String name,
      ) when name.startsWith('_'))
        name,
};

/// 首帧前的字体装载（`AppModel.initialise` 里那一段）必须覆盖 `refreshAppFont` 填的
/// **每一个**字体字段。
///
/// 回归背景（SRS「吃掉字体」）：`refreshAppFont` 早就解析了复习卡片用途
/// （`FontTarget.srsCard`）并写 `_srsCardFonts` / `_srsCardFontFamilies`，但 init 只装了
/// appUi / 视频字幕 / 游戏文本三条链。于是每次启动后复习卡面都没有字体库字体，直到用户
/// 在字体库里随手关掉再打开一个开关（触发 `refreshAppFont`）才生效。新加字体用途时只改
/// 其中一处是静默的（编译、单测都绿），所以用源码扫描把两处钉成同一份字段集合。
void main() {
  test('init 的字体装载覆盖 refreshAppFont 写的全部字段', () {
    // 按语法树取（BUG-5876），找不到就红。
    final DartSource appModel = DartSource.library(
      'lib/src/models/app_model.dart',
    );
    final Set<String> refreshFields = _assignedFields(
      appModel.body('refreshAppFont', owner: 'AppModel'),
    );
    expect(
      refreshFields,
      containsAll(<String>['_appFontFamilies', '_srsCardFonts']),
      reason: 'refreshAppFont 的字段赋值没扫到，守卫退化成空壳',
    );

    // init 那一段：主进程步骤体里，从字体文件体检起，到把 readerSettings 交给阅读源为止。
    final FunctionBody init = appModel.body(
      '_initialiseOnce',
      owner: 'AppModel',
    );
    final List<Statement> afterStart = statementsAfter(
      singleStatement(init, '_warmFontFileHealth(readerSettings);'),
    );
    final int end = afterStart.indexOf(
      singleStatement(
        init,
        'ReaderFushiSource.readerSettings = readerSettings;',
      ),
    );
    expect(end, isPositive, reason: '找不到 init 的字体装载段');
    final Set<String> initFields = <String>{
      for (final Statement s in afterStart.take(end)) ..._assignedFields(s),
    };

    for (final String field in refreshFields) {
      expect(
        initFields,
        contains(field),
        reason:
            'refreshAppFont 会写 $field，但首帧前的 init 没写：启动后这个字体用途'
            '一直是空的，要等用户改一次字体设置才生效',
      );
    }
  });
}
