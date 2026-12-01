import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/storage/app_host_steps.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';

/// 守卫：app 的宿主步骤清单 [appHostSteps] 与 [V183HostStepId] 的登记一致。
///
/// 升级门只看 `V183HostStepId.implemented`；登记改成 true 而清单里还是
/// [PendingHostStep] 时升级门会放行、库升上 183，宿主步骤却在每次启动时失败。测试开库
/// 默认放行未实现段、跳过 [HostStepRunner] 的运行期核对，所以这条一致性必须在这里静态查。
void main() {
  test('appHostSteps 恰好覆盖 app 段、顺序一致，实现位与登记一致', () {
    // 清单只按数据根派生路径、不碰盘，任意根都行。
    final List<HostStep> steps = appHostSteps(databaseDirectory: 'fushi-root');
    expect(
      steps.map((HostStep s) => s.id).toList(),
      V183HostStepId.on(HostStepSide.app),
    );
    for (final HostStep step in steps) {
      expect(
        step is PendingHostStep,
        !step.id.implemented,
        reason: '${step.id.id}: 清单实现位与 V183HostStepId.implemented 不一致',
      );
    }
    expect(
      () => checkHostStepsMatchRegistry(HostStepSide.app, steps),
      returnsNormally,
    );
  });
}
