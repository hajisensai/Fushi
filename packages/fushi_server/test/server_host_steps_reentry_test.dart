import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';
import 'package:fushi_server/src/server_host_steps.dart';
import 'package:test/test.dart';

import '../../fushi_engine/test/support/host_step_reentry.dart';

/// 服务端宿主文件步骤的重入用例登记表：[kServerHostSteps] 里每个 [FileHostStep] 一条
/// （怎么铺旧版留下的文件）。把 `PendingHostStep` 换成实现的 PR 在这里加一条，下面的守卫
/// 才会绿；每条登记都在「复制后 / 库提交后」各崩一次验重入（设计 §7.4）。
const Map<V183HostStepId, HostStepReentryCase> kServerHostStepReentryCases =
    <V183HostStepId, HostStepReentryCase>{};

/// 服务端按数据目录装出的步骤清单。步骤实现要用数据目录时，与 `runServerHostSteps` 的
/// 生产装配一起改成按目录构造，这里跟着改。
List<HostStep> _assemble(Directory dataDir) => kServerHostSteps;

void main() {
  test('kServerHostSteps 里每个已实现的步骤都登记了重入用例，且没有过期登记', () {
    expect(
      unregisteredFileHostSteps(_assemble, kServerHostStepReentryCases),
      isEmpty,
      reason: '这些服务端宿主文件步骤已实现，却没在 kServerHostStepReentryCases 登记重入用例',
    );
    expect(
      staleHostStepCases(_assemble, kServerHostStepReentryCases),
      isEmpty,
      reason: '这些登记的步骤在 kServerHostSteps 里不是 FileHostStep',
    );
  });

  for (final MapEntry<V183HostStepId, HostStepReentryCase> entry
      in kServerHostStepReentryCases.entries) {
    test('${entry.key.id}：复制后 / 库提交后崩溃，重跑与一次跑完相同', () async {
      final Directory tmp = Directory.systemTemp.createTempSync(
        'fushi_server_host_reentry_',
      );
      try {
        await expectHostStepCrashReentrant(
          side: HostStepSide.server,
          id: entry.key,
          reentryCase: entry.value,
          assemble: _assemble,
          workDir: tmp,
        );
      } finally {
        try {
          tmp.deleteSync(recursive: true);
        } on FileSystemException {
          // Windows 上后台 isolate 的句柄可能晚一步释放，残留无害。
        }
      }
    });
  }
}
