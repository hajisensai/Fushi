/// 小说「AI 标注说话人」的进程级任务表（[TtsCastAnnotateTasks]）：制作台页面、按系列跑、
/// 操作 `tts.studio.cast.annotate`（命令行 / MCP / AI 助手）都从这里起，一本书同时至多一个。
///
/// 任务不属于任何页面：谁都能查进度、取消；制作台开着时接上别处起的任务显示进度。漫画侧
/// 的对应物是 `manga_audio_annotate_tasks.dart`。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:fushi_engine/tts/render/tts_render_queue.dart';

import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_ai_editing.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_annotator.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_changes.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 一次标注要做什么。[sections] 空 = 计划里的全部章；[again] = 已标过的章也重标（用户手改
/// 过的行保留）。
class TtsCastAnnotateRequest {
  const TtsCastAnnotateRequest({
    required this.bookKey,
    required this.plan,
    this.sections = const <int>{},
    this.again = false,
  });

  final String bookKey;
  final TtsBookPlan plan;
  final Set<int> sections;
  final bool again;
}

enum TtsCastAnnotateStatus {
  running,
  completed,

  /// 用户取消（已标完的章已落盘）。
  cancelled,
  failed,
}

/// 真正跑一次标注；失败 / 取消抛 [TtsCastAnnotateFailure]。
typedef TtsCastAnnotateRunner = Future<void> Function(TtsCastAnnotateTask task);

class TtsCastAnnotateTask extends ChangeNotifier {
  TtsCastAnnotateTask._(this.request);

  final TtsCastAnnotateRequest request;
  final DateTime startedAt = DateTime.now();

  String get bookKey => request.bookKey;

  /// 当前阶段（[kTtsCastPhaseRoster] / [kTtsCastPhaseLines]）与其中完成 / 待标的章数；
  /// 还没报阶段时 [phase] 为 null。
  String? get phase => _phase;
  String? _phase;
  int get done => _done;
  int _done = 0;
  int get total => _total;
  int _total = 0;

  TtsCastAnnotateStatus get status => _status;
  TtsCastAnnotateStatus _status = TtsCastAnnotateStatus.running;
  bool get isRunning => _status == TtsCastAnnotateStatus.running;

  /// 失败原因；只在 [TtsCastAnnotateStatus.failed] 时有。
  TtsCastAnnotateFailure? get failure => _failure;
  TtsCastAnnotateFailure? _failure;

  /// 这一次标注对选角表的全部改动（撤销用，只在进程内）。
  List<TtsCastChange> get changes => _changes;
  List<TtsCastChange> _changes = const <TtsCastChange>[];

  final Completer<void> _cancel = Completer<void>();

  /// 取消信号：完成后在途的 AI 请求立刻放弃。
  Future<void> get cancelled => _cancel.future;
  bool get cancelRequested => _cancel.isCompleted;

  final Completer<void> _finished = Completer<void>();

  /// 任务结束（任何状态）时完成；不会以错误完成。
  Future<void> get finished => _finished.future;

  /// 以下三个只给运行体回报用。
  void reportProgress(int done, int total) {
    // 报了阶段就按阶段内进度显示；总进度只在没有阶段信息时兜底。
    if (_phase != null) return;
    _done = done;
    _total = total;
    notifyListeners();
  }

  void reportPhase(String phase, int done, int total) {
    _phase = phase;
    _done = done;
    _total = total;
    notifyListeners();
  }

  void reportChanges(List<TtsCastChange> changes) =>
      _changes = mergeTtsCastChanges(_changes, changes);

  /// 撤销完成：这份改动记录用掉了。
  void clearChanges() => _changes = const <TtsCastChange>[];

  bool _requestCancel() {
    if (!isRunning || _cancel.isCompleted) return false;
    _cancel.complete();
    notifyListeners();
    return true;
  }

  void _finish(TtsCastAnnotateStatus status, [TtsCastAnnotateFailure? why]) {
    _status = status;
    _failure = why;
    notifyListeners();
    _finished.complete();
  }
}

/// 任务表本身在任务开始 / 结束时 [notifyListeners]；进度听 [TtsCastAnnotateTask]。
class TtsCastAnnotateTasks extends ChangeNotifier {
  TtsCastAnnotateTasks({
    required TtsCastAnnotateRunner runner,
    required String? Function(String bookKey) blocker,
  }) : _runner = runner,
       _blocker = blocker;

  final TtsCastAnnotateRunner _runner;
  final String? Function(String bookKey) _blocker;

  /// 每本书最近一次任务（在跑或已结束，留着给「查状态」与撤销）。
  final Map<String, TtsCastAnnotateTask> _latest =
      <String, TtsCastAnnotateTask>{};

  TtsCastAnnotateTask? taskFor(String bookKey) => _latest[bookKey];

  TtsCastAnnotateTask? runningFor(String bookKey) {
    final TtsCastAnnotateTask? task = _latest[bookKey];
    return task != null && task.isRunning ? task : null;
  }

  /// 发起一次标注。这本书被占着（另一处 AI 在改、正在导入 / 导出、制作在排队）时抛
  /// [TtsCastEditBlocked]，不排队。
  TtsCastAnnotateTask start(TtsCastAnnotateRequest request) {
    final String? blocked = runningFor(request.bookKey) != null
        ? kTtsCastEditingCode
        : _blocker(request.bookKey);
    if (blocked != null) throw TtsCastEditBlocked(blocked);
    final TtsCastAnnotateTask task = TtsCastAnnotateTask._(request);
    _latest[request.bookKey] = task;
    // 运行体在第一个 await 之前就占住这本书，判据与占用之间没有空档。
    unawaited(_drive(task));
    notifyListeners();
    return task;
  }

  /// 取消这本书正在跑的标注；没有在跑（或已在取消）返回 false。
  bool cancel(String bookKey) => runningFor(bookKey)?._requestCancel() ?? false;

  Future<void> _drive(TtsCastAnnotateTask task) async {
    try {
      await _runner(task);
      task._finish(TtsCastAnnotateStatus.completed);
    } on TtsCastAnnotateFailure catch (e) {
      if (e.code == 'cancelled') {
        task._finish(TtsCastAnnotateStatus.cancelled);
      } else {
        task._finish(TtsCastAnnotateStatus.failed, e);
      }
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'TtsCastAnnotateTasks(${task.bookKey})',
        e,
        stack,
      );
      task._finish(
        TtsCastAnnotateStatus.failed,
        const TtsCastAnnotateFailure('internal'),
      );
    }
    notifyListeners();
  }
}

final Expando<TtsCastAnnotateTasks> _registries = Expando<TtsCastAnnotateTasks>(
  'TtsCastAnnotateTasks',
);

/// 这个应用（[appModel]）的标注任务表。
TtsCastAnnotateTasks ttsCastAnnotateTasksFor(AudioProductionHost appModel) =>
    _registries[appModel] ??= TtsCastAnnotateTasks(
      runner: (TtsCastAnnotateTask task) => annotateTtsCast(
        appModel: appModel,
        bookKey: task.bookKey,
        plan: task.request.plan,
        sections: task.request.sections,
        skipAnnotated: !task.request.again,
        onProgress: task.reportProgress,
        onPhase: task.reportPhase,
        onChanges: task.reportChanges,
        cancelled: task.cancelled,
      ),
      blocker: (String bookKey) =>
          ttsCastEditBlocker(bookKey) ??
          (ttsRenderQueueFor(appModel).latestFor(bookKey)?.status ==
                  TtsRenderJobStatus.queued
              ? kTtsCastRenderQueuedCode
              : null),
    );
