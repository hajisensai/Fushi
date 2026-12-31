import 'package:analyzer/dart/ast/ast.dart';

import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

/// 源码守卫：首页必须挂一个定时轮询把 app-open 全量同步周期性重跑，让「手机 / 电脑一直
/// 开着、另一端改了数据」这种没有任何事件触发的场景也能自动拉到远端改动（此前同步纯事件
/// 驱动——只在 app 打开 / 进入后台 / 关书时触发，设备静止不动就永远不同步，只能手动点
/// 「立即同步」）。
///
/// 不变式：
/// - 存在共用入口 `_triggerFullAutoSync()`，postFrame 首帧与定时器都走它（单一逻辑）。
/// - `Timer.periodic` 把该入口按 `_periodicSyncInterval` 周期触发。
/// - 轮询间隔 < `_runAutoSyncAll` 的 5 分钟冷却窗，否则 tick 卡在冷却下沿被跳过、有效周期
///   翻倍——此处固化「间隔 = 1 分钟」小于冷却。
/// - `dispose` 里 `_periodicSyncTimer?.cancel()`，避免页面销毁后 timer 泄漏。
///
/// headless widget 测试要拉起完整 AppModel 初始化 + fake time，成本高且脆；用接线守卫固化
/// 不变式防回归（对齐 home_resumed_focus_reclaim_static_test.dart 的风格）。
void main() {
  const String owner = '_HomePageState';
  final DartSource home = DartSource.file(
    'lib/src/pages/implementations/home_page.dart',
  );
  final FunctionBody init = home.body('initState', owner: owner);

  test('首帧与定时器共用全量同步入口', () {
    final String entry = home.declarationCode(
      '_triggerFullAutoSync',
      owner: owner,
    );
    expect(entry, contains('void _triggerFullAutoSync()'));
    expect(
      callsNamed(
        home.body('_triggerFullAutoSync', owner: owner),
        'triggerAutoSyncOnAppOpen',
      ),
      isNotEmpty,
    );
    expect(
      callsNamed(init, 'schedulePostFrame').any((Expression frame) {
        return nodesOf<IfStatement>(frame).any(
          (IfStatement gate) =>
              sameCode(
                gate.expression.toSource(),
                'startupModules.isEnabled(ModuleId.sync)',
              ) &&
              hasStatement(gate.thenStatement, '_triggerFullAutoSync();'),
        );
      }),
      isTrue,
      reason: '开启同步时首帧就应触发全量同步',
    );
  });

  test('定时器把全量同步按 _periodicSyncInterval 周期触发', () {
    expect(
      home.declarationCode('_periodicSyncTimer', owner: owner),
      contains('Timer? _periodicSyncTimer'),
    );
    final AssignmentExpression assignment = nodesOf<AssignmentExpression>(init)
        .singleWhere(
          (AssignmentExpression a) =>
              a.leftHandSide.toSource() == '_periodicSyncTimer',
        );
    final Expression timer = callsNamed(
      assignment.rightHandSide,
      'periodic',
    ).single;
    expect(timer.toSource(), startsWith('Timer.periodic('));
    final ArgumentList args = nodesOf<ArgumentList>(timer).first;
    expect(args.arguments.first.toSource(), '_periodicSyncInterval');
    expect(
      countExpressions(args.arguments.last, '_triggerFullAutoSync()'),
      greaterThan(0),
    );
  });

  test('轮询间隔小于 5 分钟冷却窗（避免卡冷却下沿被跳过、周期翻倍）', () {
    expect(
      home.declarationCode('_periodicSyncInterval', owner: owner),
      contains(
        'static const Duration _periodicSyncInterval = Duration(minutes: 1)',
      ),
    );
  });

  test('dispose 取消周期同步 timer（不泄漏）', () {
    expect(
      countExpressions(
        home.body('dispose', owner: owner),
        '_periodicSyncTimer?.cancel()',
      ),
      greaterThan(0),
    );
  });
}
