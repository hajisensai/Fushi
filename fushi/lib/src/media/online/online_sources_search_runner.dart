/// 搜全部来源的**聚合执行层**：逐源运行态 + 有界并发扇出，三域共用（漫画 / 视频
/// Mihon、小说 LNReader），下载中心的漫画渠道也用它。
///
/// 只依赖取数会话（[OnlineSourceSession]），不 import 任何页面。
library;

import 'package:fushi/src/media/online/host/online_source_session.dart';
import 'package:fushi/src/utils/misc/bounded_concurrency.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 单个来源的搜索进度。
enum OnlineSearchRunStatus { loading, done, empty, failed }

/// 一个来源在本次搜索里的运行态。
class OnlineSearchRun<S extends OnlineSourceSession<Object?>> {
  OnlineSearchRun({required this.session, required this.name});

  final S session;

  /// 来源名（日志用）。
  final String name;

  OnlineSearchRunStatus status = OnlineSearchRunStatus.loading;

  /// [OnlineSearchRunStatus.failed] 的原因。
  Object? error;
  List<Object?> items = const <Object?>[];
}

/// 并发跑一轮搜索：每个来源独立更新 [runs] 里自己那行并回调 [onRunUpdated]；一个源慢或
/// 失败不拖累其余。[isCancelled] 为真后不再改写任何运行态（调用方用 generation /
/// mounted 实现）。
///
/// 每个来源一个不同站点，跨站并发安全；[maxConcurrent] 限流只为不让几十个源同时打
/// 出去。要用户验证的来源在这里只记成失败：解题总是用户点按钮触发，扇出里不弹页。
Future<void> searchOnlineSources<S extends OnlineSourceSession<Object?>>({
  required List<OnlineSearchRun<S>> runs,
  required String query,
  required bool Function() isCancelled,
  required void Function(OnlineSearchRun<S> run) onRunUpdated,
  int maxConcurrent = 6,
}) => runBoundedTasks(
  runs,
  maxConcurrent: maxConcurrent,
  task: (OnlineSearchRun<S> run) =>
      _runOne(run, query, isCancelled, onRunUpdated),
);

Future<void> _runOne<S extends OnlineSourceSession<Object?>>(
  OnlineSearchRun<S> run,
  String query,
  bool Function() isCancelled,
  void Function(OnlineSearchRun<S> run) onRunUpdated,
) async {
  // 排队期间这一轮已被取消（换了关键词 / 离开页面）：还没发出的源不再发。已发出的搜索
  // 没有请求号，取消不了，只在回来后丢弃结果。
  if (isCancelled()) return;
  try {
    // 与源浏览页、AI 操作目录同一个取数会话：先取源的默认筛选再搜。
    await run.session.prepare();
    final List<Object?> items = (await run.session.fetch(
      OnlineBrowseQuery.search(query),
      1,
    )).items;
    if (isCancelled()) return;
    run.error = null;
    run.items = items;
    run.status = items.isEmpty
        ? OnlineSearchRunStatus.empty
        : OnlineSearchRunStatus.done;
  } on Object catch (error, stack) {
    if (isCancelled()) return;
    // 页面只给归一后的短句，原始异常在这里落日志。
    ErrorLogService.instance.log('OnlineSearch[${run.name}]', error, stack);
    run.error = error;
    run.status = OnlineSearchRunStatus.failed;
  }
  onRunUpdated(run);
}
