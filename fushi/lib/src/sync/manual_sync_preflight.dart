/// 控制通道发起的手动同步（`sync run`、设置行「传输 ▾」的 `config run`）开跑前的
/// 唯一一组前置检查。两个入口都经它，不各写一份（以前各抄一份，同一个「模块关着」
/// 一边回 422 一边回 409，一边唤前台一边不唤）。
///
/// 只管「能不能开跑」与「提示落在哪」：开跑本身仍是各入口的同一条反馈外壳
/// （`manual_sync_ui.dart`），它自己还有一道在飞 guard。
library;

import 'package:flutter/widgets.dart';
import 'package:fushi_cli/fushi_cli.dart' show CtlFailure;

import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi/src/sync/sync_auto_trigger.dart';
import 'package:fushi/src/sync/sync_repository.dart';

/// 前置检查要从宿主读的两样东西（AppModel 实现）：查通道启用用的库、呈现提示用的主导航器。
///
/// 窄接口而不是整个 AppModel：本文件被设置 CLI（`asset_transfer_cli`）与 ctl 路由 import，
/// 直接读 AppModel 会把它连进 lib/ 的大 import 环（import_cycle_guard_test）。
abstract interface class ManualSyncPreflightHost {
  /// 当前 Profile 的库。
  FushiDatabase get database;

  /// 主窗口的导航器（取前台 context 呈现同步提示 / 冲突对话框）。
  GlobalKey<NavigatorState> get navigatorKey;
}

/// 前置检查通过后已开跑的一次手动同步。
///
/// 包一层记录而不是直接返回 `Future<ManualSyncOutcome>`：async 函数返回 Future
/// 时会被展平等完，detached 模式（不等结果）就开不出来了。
typedef StartedManualSync = ({Future<ManualSyncOutcome> outcome});

/// 依次检查：模块门（[syncModuleGate]，关着 422）→ 已有同步在跑（409）→
/// [onlyChannels] 里每个通道都已启用（缺了 422，null = 不限通道、不查）→ 把主窗口
/// 带到前台（[focusMainWindow]）后取主导航器的 context（没就绪 / 已卸载 409）→
/// 在同一个同步段里把 context 交给 [start] 开跑。
///
/// context 只在这里取、只在这里用：取到并确认 mounted 后同步调用 [start]，中间没有
/// await，调用方拿不到可能跨 async gap 失效的 context（以前返回 context 再由两个
/// 入口各自 await 之后使用，lint `use_build_context_synchronously` 报的正是这个缝）。
/// context 用来呈现同步提示 / 冲突对话框：先唤前台，提示才不会落在后台窗口。
/// 不在这里返回 started——detached 模式下这些原因只有在这一步说清楚，否则 CLI 只拿到
/// 一句 started，app 里再静默以「同步不可用」收场。
///
/// [appModel] 取值推迟到模块门与在飞检查之后：这两道只看同步层的全局真值，不碰 app
/// 状态，主界面 / 数据库还没就绪时也照样先把原因说清楚。
Future<StartedManualSync> startManualSyncWhenRunnable({
  required ManualSyncPreflightHost Function() appModel,
  required Future<void> Function() focusMainWindow,
  required Future<ManualSyncOutcome> Function(BuildContext ui) start,
  Set<SyncAssetChannelScope>? onlyChannels,
}) async {
  if (!syncModuleGate.isOpen) {
    throw const CtlFailure.rejected('「同步与备份」模块已关闭，先在设置 → 功能模块里打开');
  }
  if (syncInProgress.value) {
    throw const CtlFailure.conflict('已有同步在进行中');
  }
  if (onlyChannels != null) {
    final Set<SyncAssetChannelScope> enabled = <SyncAssetChannelScope>{
      for (final SyncChannel channel in await enabledSyncChannelBackends(
        SyncRepository(appModel().database),
      ))
        syncAssetChannelScopeOf(channel),
    };
    final List<String> missing = <String>[
      for (final SyncAssetChannelScope scope in onlyChannels)
        if (!enabled.contains(scope)) scope.name,
    ];
    if (missing.isNotEmpty) {
      throw CtlFailure.rejected(
        '这些通道没有启用：${missing.join(', ')}（sync ls 查看可用通道）',
      );
    }
  }
  await focusMainWindow();
  final BuildContext? ui = appModel().navigatorKey.currentContext;
  if (ui == null) {
    throw const CtlFailure.conflict('主界面还没就绪，稍后再试');
  }
  if (!ui.mounted) {
    throw const CtlFailure.conflict('主界面还没就绪，稍后再试');
  }
  return (outcome: start(ui));
}
