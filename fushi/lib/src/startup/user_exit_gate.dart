import 'dart:async';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/startup/uninterruptible_tasks.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:material_ui/material_ui.dart';

/// 会结束进程的用户动作（关窗口、菜单退出、快捷键、托盘退出、安装更新、重启）的唯一闸门：
/// 有不可中断的任务在跑就先问一句。缩到托盘不算退出，不经过这里；系统关机 / 注销、安装器
/// 发来的关窗也不经过。
///
/// 窗口退出由持有它的根 State 直接 [confirm]；app 里别处的入口用 [confirmExit]，触发的人不
/// 在屏幕前的（互联远程更新、命令行）用 [refuseUnattended]。哪些入口走哪一条、哪些不走，
/// 由 `test/startup/process_ending_entry_guard_test.dart` 逐个登记。
class UserExitGate {
  UserExitGate({
    required BuildContext? Function() promptContext,
    required Future<void> Function() revealWindow,
    UninterruptibleTaskRegistry? tasks,
  }) : _promptContext = promptContext,
       _revealWindow = revealWindow,
       _tasks = tasks ?? UninterruptibleTaskRegistry.instance;

  static UserExitGate? _current;

  /// 根 State 起来时装上，卸下时撤掉（只撤自己装的那个）。
  static void install(UserExitGate gate) => _current = gate;

  static void uninstall(UserExitGate gate) {
    if (identical(_current, gate)) _current = null;
  }

  /// app 内会结束进程的动作在动手前问：true = 可以继续。还没有界面时不拦。
  static Future<bool> confirmExit() async => await _current?.confirm() ?? true;

  /// 现在 [confirmExit] 会不会弹框。
  static bool get wouldAsk => _current?.needsConfirmation ?? false;

  /// 触发的人不在屏幕前：弹框没人答，有任务在跑就直接拒绝（抛 [StateError]，写明是哪些
  /// 任务），让对方等它们结束再来。
  static void refuseUnattended({UninterruptibleTaskRegistry? tasks}) {
    final List<UninterruptibleTask> active =
        (tasks ?? UninterruptibleTaskRegistry.instance).active;
    if (active.isEmpty) return;
    throw StateError(
      '${t.exit_guard_message_task}\n'
      '${active.map(_taskLabel).toSet().map((String l) => '• $l').join('\n')}',
    );
  }

  /// 当前画面上能弹框的 context；没有（启动失败屏等）时不拦退出。
  final BuildContext? Function() _promptContext;

  /// 把主窗口带回来：从托盘 / Dock 退出时窗口可能藏着或最小化着，框弹了也看不见。
  final Future<void> Function() _revealWindow;
  final UninterruptibleTaskRegistry _tasks;

  bool _prompting = false;

  /// 现在退出要不要问。
  bool get needsConfirmation => _tasks.hasActive;

  /// 可以退出返回 true。框已经开着时再次请求退出只把窗口带回来，不叠第二个框。
  Future<bool> confirm() async {
    if (!needsConfirmation) return true;
    if (_prompting) {
      await _revealWindow();
      return false;
    }
    _prompting = true;
    try {
      await _revealWindow();
      // 唤窗口期间任务可能刚好跑完。
      if (!needsConfirmation) return true;
      final BuildContext? context = _promptContext();
      if (context == null || !context.mounted) return true;
      return await showExitConfirmDialog(context, tasks: _tasks);
    } finally {
      _prompting = false;
    }
  }
}

/// 退出确认框：列出还在跑的任务。true = 确认退出。任务在框开着时跑完，内容就地换成
/// 「已完成，可以退出」，不替用户做决定。
Future<bool> showExitConfirmDialog(
  BuildContext context, {
  required UninterruptibleTaskRegistry tasks,
}) async {
  // 换根（备份导入 / 数据迁移接管整个界面）会把 Navigator 连框一起销毁，push 的 future
  // 永远不完成；用框自己的 dispose 兜住，否则闸门一直以为框还开着，再也关不掉窗口。
  final Completer<bool?> removed = Completer<bool?>();
  final Future<bool?> answer = showAppDialog<bool>(
    context: context,
    builder: (BuildContext context) => _ExitConfirmDialog(
      tasks: tasks,
      onRemoved: () {
        if (!removed.isCompleted) removed.complete(false);
      },
    ),
  );
  return await Future.any<bool?>(<Future<bool?>>[answer, removed.future]) ??
      false;
}

String _taskLabel(UninterruptibleTask task) => switch (task.kind) {
  UninterruptibleTaskKind.deckImport =>
    task.name == null
        ? t.exit_guard_task_deck
        : t.exit_guard_task_deck_named(name: task.name!),
  UninterruptibleTaskKind.dictionaryImport => t.exit_guard_task_dictionary,
  UninterruptibleTaskKind.libraryImport => t.exit_guard_task_library,
  UninterruptibleTaskKind.backupRestore => t.exit_guard_task_restore,
  UninterruptibleTaskKind.dataRootMigration => t.exit_guard_task_data_root,
  UninterruptibleTaskKind.srsUpgrade => t.exit_guard_task_srs_upgrade,
};

class _ExitConfirmDialog extends StatefulWidget {
  const _ExitConfirmDialog({required this.tasks, required this.onRemoved});

  final UninterruptibleTaskRegistry tasks;
  final VoidCallback onRemoved;

  @override
  State<_ExitConfirmDialog> createState() => _ExitConfirmDialogState();
}

class _ExitConfirmDialogState extends State<_ExitConfirmDialog> {
  @override
  void dispose() {
    widget.onRemoved();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.tasks,
    builder: (BuildContext context, Widget? _) {
      final List<UninterruptibleTask> active = widget.tasks.active;
      final bool done = active.isEmpty;
      final bool importsOnly = active.every(
        (UninterruptibleTask task) => task.kind.isImport,
      );
      return FushiAlertDialog(
        icon: FushiDialogHeroIcon(
          icon: done ? FushiIcons.check : FushiIcons.warning,
        ),
        title: Text(t.exit_guard_title),
        scrollable: true,
        content: FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.medium),
          curve: FushiMotion.standard,
          alignment: AlignmentDirectional.topStart,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                done
                    ? t.exit_guard_done
                    : importsOnly
                    ? t.exit_guard_message_import
                    : t.exit_guard_message_task,
              ),
              // 同名的合成一行（批量导入里嵌套登记的同一件事）。
              for (final String label in active.map(_taskLabel).toSet())
                Padding(
                  padding: const EdgeInsetsDirectional.only(top: 8),
                  child: Text('• $label'),
                ),
            ],
          ),
        ),
        actions: <Widget>[
          FushiDialogAction(
            key: const ValueKey<String>('exit-guard-quit'),
            label: t.exit_guard_quit,
            kind: done
                ? FushiDialogActionKind.secondary
                : FushiDialogActionKind.destructive,
            onPressed: () => Navigator.of(context).pop(true),
          ),
          // 误关是这个框要防的事：回车落在「继续」上。
          FushiDialogAction(
            key: const ValueKey<String>('exit-guard-stay'),
            label: done
                ? t.cancel
                : importsOnly
                ? t.exit_guard_keep_import
                : t.exit_guard_keep_task,
            kind: FushiDialogActionKind.primary,
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(false),
          ),
        ],
      );
    },
  );
}
