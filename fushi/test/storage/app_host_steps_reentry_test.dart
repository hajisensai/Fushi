import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/storage/app_host_steps.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';

import '../../../packages/fushi_engine/test/support/host_step_reentry.dart';

/// app 宿主文件步骤的重入用例登记表：[kAppHostSteps] 里每个 [FileHostStep] 一条（怎么铺
/// 旧版留下的文件：`local_audio_*.db`、LNReader `state.json`、旧 JSON 下载计划等）。把
/// `PendingHostStep` 换成实现的 PR 在这里加一条，下面的守卫才会绿；每条登记都在「复制后 /
/// 库提交后」各崩一次验重入（设计 §7.4）。
const Map<V183HostStepId, HostStepReentryCase> kAppHostStepReentryCases =
    <V183HostStepId, HostStepReentryCase>{};

/// app 按数据目录装出的步骤清单。步骤实现要用数据目录时，与 `runAppHostSteps` 的生产装配
/// 一起改成按目录构造，这里跟着改。
List<HostStep> _assemble(Directory dataDir) => kAppHostSteps;

void main() {
  test('kAppHostSteps 里每个已实现的步骤都登记了重入用例，且没有过期登记', () {
    expect(
      unregisteredFileHostSteps(_assemble, kAppHostStepReentryCases),
      isEmpty,
      reason: '这些 app 宿主文件步骤已实现，却没在 kAppHostStepReentryCases 登记重入用例',
    );
    expect(
      staleHostStepCases(_assemble, kAppHostStepReentryCases),
      isEmpty,
      reason: '这些登记的步骤在 kAppHostSteps 里不是 FileHostStep',
    );
  });

  for (final MapEntry<V183HostStepId, HostStepReentryCase> entry
      in kAppHostStepReentryCases.entries) {
    test('${entry.key.id}：复制后 / 库提交后崩溃，重跑与一次跑完相同', () async {
      final Directory tmp = Directory.systemTemp.createTempSync(
        'fushi_app_host_reentry_',
      );
      try {
        await expectHostStepCrashReentrant(
          side: HostStepSide.app,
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
