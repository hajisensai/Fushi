import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';

/// 一个下载任务的状态 → [OpTaskStatus]（新建操作的长任务读数；app 的「发现页下载」等
/// 别的长任务也按 jobId 读同一份）。种子任务的 `lifecycle` 是
/// `VideoDownloadJobLifecycle`（active / needsAttention / completed / failed /
/// cancelled），app 直链任务是 `DiscoveryDownloadStatus`（queued / running /
/// waitingRetry / done / failed / cancelled）。`needsAttention` = 流水线停下等人处理，
/// 不会自己再推进，对轮询而言是终点：报告未成功并带上 `lastError`。
OpTaskStatus downloadJobTaskStatus(Map<String, Object?> job, String jobId) {
  final String lifecycle = '${job['lifecycle']}';
  final String label = 'download ${_text(job['title']) ?? jobId}';
  if (lifecycle == VideoDownloadJobLifecycle.completed || lifecycle == 'done') {
    final String? detail = _text(job['imported']) ?? _basename(job['filePath']);
    return OpTaskStatus(
      terminal: true,
      succeeded: true,
      summary: detail == null
          ? '$label $lifecycle'
          : '$label $lifecycle: $detail',
      data: job,
    );
  }
  if (lifecycle == VideoDownloadJobLifecycle.needsAttention ||
      lifecycle == VideoDownloadJobLifecycle.failed ||
      lifecycle == VideoDownloadJobLifecycle.cancelled) {
    final String? error = _text(job['lastError']);
    return OpTaskStatus(
      terminal: true,
      summary: error == null
          ? '$label $lifecycle'
          : '$label $lifecycle: $error',
      data: job,
    );
  }
  return OpTaskStatus(terminal: false, summary: '$label $lifecycle', data: job);
}

String? _text(Object? raw) {
  final String? value = raw?.toString().trim();
  return value == null || value.isEmpty ? null : value;
}

String? _basename(Object? path) {
  final String? value = _text(path);
  if (value == null) return null;
  final List<String> parts = value.split(RegExp(r'[\\/]'));
  return parts.lastWhere((String s) => s.isNotEmpty, orElse: () => value);
}
