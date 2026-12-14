/// 设置页「词典 / 本地音频数据库 / 字体 · 传输 ▾」那几行（云备份页与互联页各一组）
/// 在控制通道上的等价操作：`fushi_cli config run <行 id> --arg direction=upload|download`
/// （行 id：云备份页 `sync.<dictionary|local_audio|fonts>_transfer`，互联页
/// `interconnect.<…>_transfer`；AI 助手经同一个 `settings.run`）。
///
/// 与行尾菜单同一条路径 [runAssetTransferWithFeedback]：模块门、在飞 guard、逐通道
/// 冲突呈现、鉴权失效登出都不另写一份；这里只把菜单选的方向改成参数，并在开跑前把
/// 「模块关着 / 已有同步在跑 / 这类通道没启用」说清楚（否则 detached 模式只会回一句
/// started，再在 app 里静默以「同步不可用」收场）。
library;

import 'dart:async';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/sync/manual_sync_ui.dart'
    show runAssetTransferWithFeedback;
import 'package:fushi/src/sync/sync_auto_trigger.dart';
import 'package:fushi/src/sync/sync_module_gate.dart' show syncModuleGate;
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_task_board.dart' show syncInProgress;

/// 方向参数的线上写法 → [SyncAssetDirection]（`both` 是自动同步用的，不给手动入口）。
SyncAssetDirection parseAssetTransferDirection(String raw) =>
    switch (raw.trim().toLowerCase()) {
      'upload' || 'up' || 'push' => SyncAssetDirection.upload,
      'download' || 'down' || 'pull' => SyncAssetDirection.download,
      _ => throw ArgumentError('direction 只能是 upload / download，收到「$raw」'),
    };

/// 一行「传输 ▾」的控制通道入口：[kind] 资产、[scope] 通道（云备份页 / 互联页）。
SettingsCliAction assetTransferCliAction(
  SyncAssetKind kind,
  SyncAssetChannelScope scope,
) => SettingsCliAction(
  params: const <SettingsCliParam>[
    SettingsCliParam(
      'direction',
      help: 'upload = 把本机独有的推上去；download = 把远端独有的拉下来',
    ),
    SettingsCliParam(
      'wait',
      help: 'true = 等传完再返回（缺省立即返回，进度看 sync ls / app 里的进度条）',
      required: false,
    ),
  ],
  run: (SettingsContext c, Map<String, String> args) => runAssetTransferForCli(
    c,
    kind: kind,
    scope: scope,
    direction: parseAssetTransferDirection(args['direction']!),
    wait: args['wait'] == 'true',
  ),
);

/// 跑一次资产传输（见库注释）。[wait] = false 时开跑即返回 `started`。
Future<Map<String, Object?>> runAssetTransferForCli(
  SettingsContext settings, {
  required SyncAssetKind kind,
  required SyncAssetChannelScope scope,
  required SyncAssetDirection direction,
  required bool wait,
}) async {
  if (!syncModuleGate.isOpen) {
    throw StateError('「同步与备份」模块已关闭，先在设置 → 功能模块里打开');
  }
  if (syncInProgress.value) throw StateError('已有同步在进行中');
  final AppModel appModel = settings.appModel;
  final bool channelEnabled = (await enabledSyncChannelBackends(
    SyncRepository(appModel.database),
  )).any((SyncChannel channel) => syncAssetChannelScopeOf(channel) == scope);
  if (!channelEnabled) {
    throw StateError(
      scope == SyncAssetChannelScope.interconnect
          ? '没有已连接的互联对端（sync ls 查看可用通道）'
          : '云备份通道没有启用（sync ls 查看可用通道）',
    );
  }
  if (!settings.context.mounted) throw StateError('主界面还没就绪，稍后再试');
  final Future<ManualSyncOutcome> run = runAssetTransferWithFeedback(
    context: settings.context,
    appModel: appModel,
    kind: kind,
    direction: direction,
    scope: scope,
  );
  final Map<String, Object?> target = <String, Object?>{
    'kind': kind.name,
    'channel': scope.name,
    'direction': direction.name,
  };
  if (!wait) {
    // 外壳全程不抛（错误转成 app 里的提示），detached 不会漏掉未处理的异常。
    unawaited(run);
    return <String, Object?>{...target, 'started': true};
  }
  final ManualSyncOutcome outcome = await run;
  return <String, Object?>{
    ...target,
    'ok': outcome == ManualSyncOutcome.completed,
    'outcome': outcome.name,
  };
}
