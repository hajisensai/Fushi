// BUG-6040：入口在偏好装载前就装「制卡提示」过滤器（主进程在 main() 里拿到 AppModel 后、
// initialise() 之前；弹窗进程在 initialiseForDictionaryPopup() 之前）。过滤器必须是每次
// 现读的闭包——当场读偏好仓库（`= appModel.prefsRepo.mineNoticeShown` 这类 tear-off）会抛
// PrefsNotLoadedError，主进程起不来（白屏），弹窗进程连初始化都不开始。
//
// 过滤器是进程级接线，只在入口函数里装：装在根组件 State 上（initState）既要登记撤销，
// 又会让闭包捕获 State 的 ref（initstate_resource_rollback_guard_test 管这一半）。
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

void main() {
  for (final String entry in <String>[
    'lib/app_main.dart',
    'lib/popup_main.dart',
  ]) {
    test('$entry 的 mineNoticeFilter 在入口函数里装成现读偏好的闭包', () {
      final List<AssignmentExpression> assignments = <AssignmentExpression>[
        for (final AssignmentExpression a in nodesOf<AssignmentExpression>(
          DartSource.file(entry).unit,
        ))
          if (sameCode(
            a.leftHandSide.toSource(),
            'FushiToast.mineNoticeFilter',
          ))
            a,
      ];
      expect(assignments, hasLength(1), reason: '$entry 应恰好装一次过滤器');
      final AssignmentExpression assignment = assignments.single;
      expect(
        assignment.rightHandSide,
        isA<FunctionExpression>(),
        reason: '过滤器必须是闭包，在调用时才读偏好；当场读会在偏好装载前抛',
      );
      expect(
        assignment.thisOrAncestorOfType<ClassDeclaration>(),
        isNull,
        reason: '过滤器是进程级接线，装在入口函数里，不挂在某个 State 的生命周期上',
      );
    });
  }
}
