import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/server_host_steps.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:test/test.dart';

/// 守卫：服务端的宿主步骤清单 [serverHostSteps] 与 [V183HostStepId] 的登记一致。
///
/// 升级门只看 `V183HostStepId.implemented`；登记改成 true 而清单里还是
/// [PendingHostStep] 时升级门会放行、库升上 183，宿主步骤却在每次启动时失败。测试开库
/// 默认放行未实现段、跳过 [HostStepRunner] 的运行期核对，所以这条一致性必须在这里静态查。
const String _kDataDir = '/srv/fushi';

void main() {
  late FushiDatabase db;

  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  test('serverHostSteps 恰好覆盖 server 段、顺序一致，实现位与登记一致', () {
    final List<HostStep> steps = serverHostSteps(
      ServerPaths(_kDataDir),
      db,
      ServerConfig.defaults(dataDir: _kDataDir),
    );
    expect(
      steps.map((HostStep s) => s.id).toList(),
      V183HostStepId.on(HostStepSide.server),
    );
    for (final HostStep step in steps) {
      expect(
        step is PendingHostStep,
        !step.id.implemented,
        reason: '${step.id.id}: 清单实现位与 V183HostStepId.implemented 不一致',
      );
    }
    expect(
      () => checkHostStepsMatchRegistry(HostStepSide.server, steps),
      returnsNormally,
    );
  });
}
