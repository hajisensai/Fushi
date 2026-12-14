/// 后台动作的真实结果 → 任务终态（[AdminTaskOutcome]）的唯一口径。
///
/// 四个后台动作（扫描 / 补刮 / AI 识别 / 拉模型）的实现大多**不抛**：单个作品、
/// 单个文件出的错只记进结果对象（刮削报告的 `failedWorks` / `errors`、扫描摘要的
/// `errors`），下载流正常结束也不等于模型就绪。终态因此不能只看「有没有抛」，要
/// 把结果对象读完再判。四条共用同一张表：
///
/// | 情况 | 终态 |
/// |---|---|
/// | 被取消 | failed，summary `cancelled` |
/// | 有出错 / 被跳过没真正跑的，且**没有任何一项成功** | failed，summary 带错误摘要 |
/// | 干净跑完，只是没有收获（没认出来 / 没有可做的） | succeeded，summary 如实写 |
/// | 有成功也有出错 | succeeded，summary 与 result 带出错数 |
///
/// 实现抛异常的情况由任务表直接记成 failed + error，不经这里。
library;

import 'package:fushi_engine/media/video/metadata/video_library_scrape_sweep.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_ai_identity.dart'
    show VideoScrapeAiIdentityNote;
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:fushi_server/src/admin/admin_tasks.dart';
import 'package:fushi_server/src/library_scanner.dart';
import 'package:fushi_server/src/video_scrape_host.dart';

/// 错误摘要里最多带几条原因、每条最多多长（任务摘要是给人 / AI 会话看的一句话，
/// 全文在 result 里）。
const int _digestReasons = 2;
const int _digestReasonChars = 200;

/// `N error(s): 原因1; 原因2 (+k more)`。
String _errorDigest(List<String> reasons) {
  String clip(String text) {
    final String flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return flat.length <= _digestReasonChars
        ? flat
        : '${flat.substring(0, _digestReasonChars)}…';
  }

  final int more = reasons.length - _digestReasons;
  return '${reasons.length} error${reasons.length == 1 ? '' : 's'}: '
      '${reasons.take(_digestReasons).map(clip).join('; ')}'
      '${more > 0 ? ' (+$more more)' : ''}';
}

/// 一份刮削报告 → 终态。[finished] 是干净跑完时的摘要；[extraFaults] 是报告的
/// errors 之外、调用方认定的出错（AI 识别里 AI 没被问到 / 请求失败）。
AdminTaskOutcome _scrapeReportOutcome(
  SourceScrapeReport report, {
  required String finished,
  required Object? result,
  List<String> extraFaults = const <String>[],
}) {
  if (report.cancelled) {
    return AdminTaskOutcome(
      succeeded: false,
      summary: 'cancelled',
      result: result,
    );
  }
  final List<String> reasons = <String>[
    for (final SourceScrapeIssue issue in report.faults) issue.reason,
    ...extraFaults,
  ];
  if (reasons.isEmpty && report.faultedWorks > 0) {
    // 协调器每次记 failed 都配一条 errors；真出现只有计数没有记录的报告，也不能
    // 因为拿不到原因就当它没出错。
    reasons.add('${report.faultedWorks} works failed without a recorded error');
  }
  if (reasons.isEmpty) {
    return AdminTaskOutcome(summary: finished, result: result);
  }
  final String digest = _errorDigest(reasons);
  return report.succeededWorks > 0
      ? AdminTaskOutcome(summary: '$finished; $digest', result: result)
      : AdminTaskOutcome(
          succeeded: false,
          summary: 'failed: $digest',
          result: result,
        );
}

/// 一次 AI 识别的刮削报告 → AI 识别任务的终态。
///
/// * 认出来了 → succeeded，`identified`；
/// * 干净跑完但没认出来（查无 / AI 看过候选没采用）→ succeeded，`not identified`；
/// * 没认出来，且这一趟出了错或根本没真正跑 → failed，summary 带原因：资料源
///   5xx / 写库抛错 / AniDB 封禁期间整部被跳过（报告的 `faults`），AI 请求失败
///   （`ai:failed` 记录），或者这台主机没有装配 / 指派 AI（[aiAvailable] 为
///   false——那一趟只是照常重刮了一遍，AI 没被问到，不能报成「AI 看过了没认出」）；
/// * 被取消 → failed，`cancelled`（协调器取消时抛 `VideoSourceScrapeCancelled`，
///   由任务表记成 failed + error；报告自己带 `cancelled` 的也同样判）。
AdminTaskOutcome scrapeAiIdentifyTaskOutcome(
  SourceScrapeReport report, {
  required bool aiAvailable,
}) {
  final bool identified = report.succeededWorks > 0;
  return _scrapeReportOutcome(
    report,
    finished: identified ? 'identified' : 'not identified',
    result: scrapeReportJson(report),
    extraFaults: <String>[
      if (!identified && !aiAvailable)
        'AI identification is not configured on this host; '
            'the work was only re-scraped',
      if (!identified)
        for (final VideoScrapeAiIdentityNote note in report.aiFailures)
          'AI request failed${note.reason.isEmpty ? '' : ': ${note.reason}'}',
    ],
  );
}

/// 一轮补刮的结果 → 补刮任务的终态（`POST /api/admin/scrape/sweep` 登记的任务）。
///
/// 发了批次并跑完的，按这一批的报告判（同 AI 识别那张表：一部都没成、又有出错
/// 的批次是 failed）；没有可补刮的作品是 succeeded；没跑成的——批次 / 计划出错、
/// 被取消、总闸关着没发批次——是 failed。
AdminTaskOutcome scrapeSweepTaskOutcome(
  VideoScrapeSweepRound round, {
  required Map<String, Object?> result,
}) {
  AdminTaskOutcome notRun(String summary) =>
      AdminTaskOutcome(succeeded: false, summary: summary, result: result);
  final SourceScrapeReport? report = round.report;
  return switch (round.status) {
    VideoScrapeSweepStatus.completed =>
      report == null
          // 补刮器只在拿到报告时才报 completed；没有报告就无从说这一批成了。
          ? notRun('failed: the batch finished without a report')
          : _scrapeReportOutcome(
              report,
              finished:
                  'batch finished: ${report.totalWorks} works, '
                  '${report.succeededWorks} identified, '
                  '${report.unidentifiedWorks} not identified, '
                  '${report.faultedWorks} failed',
              result: result,
            ),
    VideoScrapeSweepStatus.nothingToDo => AdminTaskOutcome(
      summary: 'nothing to scrape',
      result: result,
    ),
    VideoScrapeSweepStatus.disabled => notRun('skipped: scan_scrape is off'),
    // [ServerVideoScrape.sweep] 等到兑现的那一轮才返回，正常读不到这个状态；
    // 真读到了也只能如实说没跑。
    VideoScrapeSweepStatus.deferred => notRun(
      'skipped: another scrape batch is running',
    ),
    VideoScrapeSweepStatus.failed => notRun('failed: ${round.error}'),
    VideoScrapeSweepStatus.cancelled => notRun('cancelled'),
  };
}

/// 一次扫描的摘要 → 扫描任务的终态。
///
/// 扫描器逐文件 / 逐库根 catch，出错只记进 [ScanSummary.errors]、不抛。有出错且
/// 一个条目都没处理成（库根不存在、整个根读不了……）→ failed；处理成了一部分的
/// 仍是 succeeded，摘要里带 `errors N`，明细在 result.errors。
AdminTaskOutcome scanTaskOutcome(ScanSummary summary) {
  final Map<String, Object?> result = <String, Object?>{
    'errors': summary.errors,
    'notes': summary.pruneNotes,
  };
  if (summary.errors.isNotEmpty && summary.handledItems == 0) {
    return AdminTaskOutcome(
      succeeded: false,
      summary: 'failed: ${_errorDigest(summary.errors)}',
      result: result,
    );
  }
  return AdminTaskOutcome(summary: '$summary', result: result);
}

/// 拉模型的下载流结束之后、按模型**此刻的就绪状态**定终态。
///
/// 下载失败以流错误抛出（任务表记 failed + error）；但流正常结束不等于模型能用：
/// 没有下载源的文件（自定义 OCR 槽的识别器与字典要用户自己导入）下载器根本不
/// 碰，清单为空时流直接结束。所以跑完再读一次就绪状态，没齐就是 failed。
AdminTaskOutcome modelPullTaskOutcome(
  String model, {
  required bool ready,
  required int obtainedBytes,
  required int totalBytes,
}) {
  final Map<String, Object?> result = <String, Object?>{
    'ready': ready,
    'obtainedBytes': obtainedBytes,
    'totalBytes': totalBytes,
  };
  return ready
      ? AdminTaskOutcome(summary: 'model $model downloaded', result: result)
      : AdminTaskOutcome(
          succeeded: false,
          summary:
              'failed: model $model is still not ready after the download '
              'finished ($obtainedBytes of $totalBytes bytes on disk)',
          result: result,
        );
}
