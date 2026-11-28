/// admin API 后台动作的任务表：库扫描、补刮、AI 识别、拉模型这类「启动就返回、在
/// 后台跑」的动作在这里登记成带 id 的任务。启动回包带 `taskId`，
/// `GET /api/admin/tasks/<id>` 按 id 读状态，结束（成功或失败）都留下终态。
///
/// **只在进程内**：不落盘。服务端重启后任务表是空的，旧 id 读出来是 404——轮询方
/// （[OpTaskWatcher]）把 404 当「任务已结束、没成功」处理。
///
/// 同一种动作对同一个对象（[AdminTask.subject]）同一时刻只有一个在跑的任务：再启动
/// 一次拿到的是正在跑的那一条（[AdminTasks.start] 的 `started: false`），不会并发
/// 跑第二份。
library;

import 'dart:async';
import 'dart:math';

/// 任务状态（线上值就是枚举名）。
enum AdminTaskState {
  running,
  succeeded,
  failed;

  bool get terminal => this != AdminTaskState.running;
}

/// 任务种类（线上值；`GET /api/admin/tasks` 的 `kind`）。
abstract final class AdminTaskKind {
  static const String scan = 'scan';
  static const String scrapeSweep = 'scrape.sweep';
  static const String scrapeAiIdentify = 'scrape.ai-identify';
  static const String modelPull = 'model.pull';
}

/// 一个后台动作跑完的结果。抛异常 = 失败；正常返回但**没跑成**（被取消、被跳过、
/// 一项都没成又记了错）用 [succeeded] `false`。干净跑完只是没有收获（AI 没认出
/// 来），或成了一部分、另有个别出错的，仍是成功，细节写进 [summary] / [result]。
/// 结果对象 → 终态的口径只在 `admin_task_outcomes.dart` 写一次。
class AdminTaskOutcome {
  const AdminTaskOutcome({this.succeeded = true, this.summary, this.result});

  final bool succeeded;

  /// 给人看的一句话。
  final String? summary;

  /// 可 JSON 编码的结果细节。
  final Object? result;
}

/// 任务表里的一条。
class AdminTask {
  AdminTask._({
    required this.id,
    required this.kind,
    required this.subject,
    required this.startedAt,
  });

  final String id;

  /// 见 [AdminTaskKind]。
  final String kind;

  /// 动作的对象（模型名、待确认作品 id）；不分对象的动作为 null。
  final String? subject;

  final DateTime startedAt;

  AdminTaskState _state = AdminTaskState.running;
  DateTime? _finishedAt;
  String? _summary;
  String? _error;
  Object? _result;

  AdminTaskState get state => _state;
  DateTime? get finishedAt => _finishedAt;
  String? get summary => _summary;
  String? get error => _error;
  Object? get result => _result;

  Map<String, Object?> toJson() => <String, Object?>{
    'taskId': id,
    'kind': kind,
    if (subject != null) 'subject': subject,
    'state': _state.name,
    'startedAt': startedAt.toIso8601String(),
    if (_finishedAt != null) 'finishedAt': _finishedAt!.toIso8601String(),
    if (_summary != null) 'summary': _summary,
    if (_error != null) 'error': _error,
    if (_result != null) 'result': _result,
  };
}

/// 进程内任务表。
class AdminTasks {
  AdminTasks({
    DateTime Function()? clock,
    this.keepFinished = 100,
    String Function()? newId,
  }) : _clock = clock ?? DateTime.now,
       _newId = newId ?? _randomId;

  final DateTime Function() _clock;
  final String Function() _newId;

  /// 结束的任务最多留多少条（在跑的不计、不清）。
  final int keepFinished;

  /// 按登记顺序。
  final Map<String, AdminTask> _tasks = <String, AdminTask>{};

  // 随机 id：重启后任务表清空，存档对话里的旧 id 不能撞上新任务。
  static String _randomId() {
    final Random random = Random.secure();
    return <String>[
      for (int i = 0; i < 8; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  AdminTask? operator [](String id) => _tasks[id];

  /// [kind]（+ [subject]）此刻在跑的那一条。
  AdminTask? running(String kind, {String? subject}) {
    for (final AdminTask task in _tasks.values) {
      if (task.kind == kind &&
          task.subject == subject &&
          !task.state.terminal) {
        return task;
      }
    }
    return null;
  }

  /// [kind] 此刻有没有在跑的（不分对象）。
  bool anyRunning(String kind) => _tasks.values.any(
    (AdminTask task) => task.kind == kind && !task.state.terminal,
  );

  /// 新的在前。
  List<AdminTask> list() => _tasks.values.toList().reversed.toList();

  /// 登记并开始跑 [run]；[kind] + [subject] 已有在跑的就返回那一条、不跑第二份
  /// （`started: false`）。[run] 在本调用返回前就已同步起跑。失败（抛异常）记进终态，
  /// 另经 [onError] 交给调用方记日志。
  ({AdminTask task, bool started}) start(
    String kind, {
    String? subject,
    required Future<AdminTaskOutcome> Function() run,
    void Function(Object error, StackTrace stack)? onError,
  }) {
    final AdminTask? existing = running(kind, subject: subject);
    if (existing != null) return (task: existing, started: false);
    final AdminTask task = AdminTask._(
      id: _newId(),
      kind: kind,
      subject: subject,
      startedAt: _clock(),
    );
    _tasks[task.id] = task;
    unawaited(_drive(task, run, onError));
    return (task: task, started: true);
  }

  Future<void> _drive(
    AdminTask task,
    Future<AdminTaskOutcome> Function() run,
    void Function(Object error, StackTrace stack)? onError,
  ) async {
    try {
      final AdminTaskOutcome outcome = await run();
      task
        .._summary = outcome.summary
        .._result = outcome.result
        .._state = outcome.succeeded
            ? AdminTaskState.succeeded
            : AdminTaskState.failed;
    } on Object catch (error, stack) {
      task
        .._error = '$error'
        .._state = AdminTaskState.failed;
      onError?.call(error, stack);
    } finally {
      task._finishedAt = _clock();
      _trim();
    }
  }

  void _trim() {
    final List<String> finished = <String>[
      for (final AdminTask task in _tasks.values)
        if (task.state.terminal) task.id,
    ];
    for (int i = 0; i < finished.length - keepFinished; i++) {
      _tasks.remove(finished[i]);
    }
  }
}
