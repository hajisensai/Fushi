import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_legacy_state.dart';
import 'package:fushi/src/media/torrent/video_download_legacy_importer.dart';
import 'package:fushi/src/storage/app_host_steps.dart';
import 'package:fushi/src/storage/app_layout_step.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';

/// 守卫：app 的宿主步骤清单 [appHostSteps] 与 [V183HostStepId] 的登记一致。
///
/// 升级门只看 `V183HostStepId.implemented`；登记改成 true 而清单里还是
/// [PendingHostStep] 时升级门会放行、库升上 183，宿主步骤却在每次启动时失败。测试开库
/// 默认放行未实现段、跳过 [HostStepRunner] 的运行期核对，所以这条一致性必须在这里静态查。
///
/// 清单要运行期参数（下载数据根、后端解析等），这里用占位参数构造——占位值只进步骤的
/// 字段、构造期不会被调用，清单的形状（哪一位是哪种实现）与生产完全相同。
void main() {
  test('appHostSteps 恰好覆盖 app 段、顺序一致，实现位与登记一致', () {
    // 清单只按数据根派生路径、不碰盘；解析器只进步骤字段，构造期不会被调用。
    final List<HostStep> steps = appHostSteps(
      databaseDirectory: 'fushi-root',
      platformSupportDirectory: 'fushi-platform-support',
      legacyDownloadImport: VideoDownloadLegacyImportStep(
        baseDirectory: Directory('unused'),
        resolveBackend: () =>
            throw StateError('guard: backend resolver must not run'),
        resolveSubscriptionTargetSourceId: (FushiDatabase _) =>
            throw StateError('guard: target resolver must not run'),
      ),
    );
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
      steps.singleWhere((HostStep s) => s.id == V183HostStepId.d2LayoutApp),
      isA<AppLayoutStep>(),
    );
    final HostStep n1 = steps.singleWhere(
      (HostStep s) => s.id == V183HostStepId.n1LegacyPlansFinal,
    );
    expect(n1, isA<VideoDownloadLegacyImportStep>());
    expect(
      steps.singleWhere(
        (HostStep s) => s.id == V183HostStepId.m2LnreaderImport,
      ),
      isA<LnReaderLegacyImportStep>(),
    );
    expect(
      () => checkHostStepsMatchRegistry(HostStepSide.app, steps),
      returnsNormally,
    );
  });

  test('不带下载中心的构建（iOS）清单照样过登记核对：n1 是 AbsentHostStep，不是 Pending', () {
    // 换成 PendingHostStep 会在执行器构造期抛 StateError，app 每次启动都初始化失败。
    final List<HostStep> steps = appHostSteps(
      databaseDirectory: 'fushi-root',
      platformSupportDirectory: 'fushi-platform-support',
      legacyDownloadImport: null,
    );
    expect(steps.last, isA<AbsentHostStep>());
    expect(
      () => checkHostStepsMatchRegistry(HostStepSide.app, steps),
      returnsNormally,
    );
  });
}
