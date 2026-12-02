// The exit codes of tool/heavy.dart, tool/dist_test.dart and the tools that
// share their scheduler entry (flutter_test_failures, pre_push_check): the
// one table. Every constant below is what those entries return; the table
// in docs/agent/heavy-lease.md §5 is rendered from [kHeavyExitCodes]
// ([renderHeavyExitCodeTable]) and test/tools/heavy_exit_codes_test.dart
// fails when the two differ or when an entry exits with a bare number.
//
// Why one table (2026-11-30): a single job no node could run and a job
// stream that closed without an end both exited 75, which the table said
// meant "--wait-max-min ran out / predicted to wait too long" -- so an
// agent queued the command again for a batch run instead of reading it as
// "nothing can run this here". Codes were spread over five files.

/// One exit code and what it means.
class HeavyExitCode {
  const HeavyExitCode(this.code, this.meaning, this.lastLine);

  final int code;

  /// What it means (one table cell, markdown).
  final String meaning;

  /// What the last line / output says (one table cell, markdown).
  final String lastLine;
}

/// Success, `CACHED PASS` included.
const int kHeavyOkExit = 0;

/// A job's red verdict (a command's own non-zero code passes through).
const int kHeavyRedExit = 1;

/// The SDK does not match `fushi/.fvmrc`.
const int kHeavySdkMismatchExit = 2;

/// Usage error, test entry mismatch, a job that cannot be planned.
const int kHeavyUsageExit = 64;

/// The native libraries do not match the source and cannot be made to.
const int kHeavyNativeLibsExit = 69;

/// The scheduler could not be reached or started, or went away twice for
/// one run (sched_entry.dart: one reconnect and resubmit first).
const int kHeavyUnavailableExit = 71;

/// Not run: no node can run it at all as things are, structurally -- none
/// with its platform / capabilities, every candidate barred for this run
/// (left out by --workers / --no-local, no snapshot for remote nodes,
/// another Flutter, past its memory limit: sched_policy.dart
/// _memoryLimitBar, a remote node's held to what its worker could ever
/// admit) or every candidate failed it. A test job exits with it when every
/// suite that did not run was handed back so, one of them structurally,
/// and none that ran failed (sched_dist_job.dart schedTestExitCode). Not a
/// wait that ran out: queueing it again changes nothing until the nodes or
/// the options do. A unit some node could run but none was available to
/// (unhealthy, its slots someone else's, its worker short of memory now)
/// for kSchedStalledFor is a wait that ran out: [kHeavyHopelessExit].
const int kHeavyUnplaceableExit = 72;

/// The run exited 0, but the working tree it started on had changed when
/// it ended (or could no longer be fingerprinted): no verdict, not
/// remembered (heavy_result_cache.dart heavySettledExit). Run it again on
/// a tree nobody edits meanwhile.
const int kHeavyTreeChangedExit = 73;

/// The checkout the run started in (or its `.git`) was gone when it ended:
/// failed, whatever the command said, never remembered.
const int kHeavyTreeGoneExit = 74;

/// --wait-max-min ran out, or the scheduler predicts it would (the worktree
/// / native library lock waits included), or a distributed job's units
/// some node could run found none available for kSchedStalledFor in total
/// (sched_dist_job.dart schedTestExitCode, SchedUnplaceable.stalled). Not
/// run; queue it again later.
const int kHeavyHopelessExit = 75;

/// Nothing the command started used any CPU time for 30 minutes (hung).
const int kHeavyIdleExit = 76;

/// Whoever started the run is gone.
const int kHeavyCallerGoneExit = 78;

/// A newer submission of the same command from the same directory took
/// its place. Not 79: that is package:test's "no tests ran"
/// (dist_results.dart kTestNoTestsRanExitCode), which a wrapped
/// `flutter test` passes through -- the two read alike (review of #4694).
const int kHeavySupersededExit = 80;

/// --max-minutes ran out.
const int kHeavyTimedOutExit = 124;

/// The command could not be started / found.
const int kHeavyCannotStartExit = 127;

/// Ctrl-C.
const int kHeavyInterruptedExit = 130;

/// The table, in order.
const List<HeavyExitCode> kHeavyExitCodes = <HeavyExitCode>[
  HeavyExitCode(
    kHeavyOkExit,
    '成功（含 `CACHED PASS`）',
    '本机：`heavy: <命令> -> exit 0, slot N, waited N s, ran N s, peak N MB '
        'of N MB cap`；作业：`DIST ... VERDICT/ANALYZE/BUILD`',
  ),
  HeavyExitCode(kHeavyRedExit, '作业判红（命令自己的其它非零退出码原样透传）', '同上'),
  HeavyExitCode(kHeavySdkMismatchExit, 'SDK 版本与 `.fvmrc` 不符', 'SDK 检查的说明'),
  HeavyExitCode(
    kHeavyUsageExit,
    '用法错误、测试入口不匹配、作业无法规划',
    '`usage: ...` / `heavy: ...`',
  ),
  HeavyExitCode(kHeavyNativeLibsExit, '原生库与源码不符且备不出', '`heavy: <原因>`'),
  HeavyExitCode(
    kHeavyUnavailableExit,
    '调度器连不上 / 起不来，或本次运行两次中途消失（含作业的事件流没结束就断开）',
    '`heavy: scheduler unavailable: ...; not running <命令>` / '
        '`NOT RUN - scheduler: ...`',
  ),
  HeavyExitCode(
    kHeavyUnplaceableExit,
    '没跑：**结构上**没有节点能跑它，逐节点写明原因（没有该平台 / 能力的节点，或候选节点都被本次排除：'
        '`--workers` / `--no-local`、远端没有快照、Flutter 版本不同、需求超过节点内存上限'
        '（远端上限不超过「内存 − 余量」，即 worker 最多能准入的量），或都失败过）。'
        'test 作业：没跑的 suite 都是被交回的、其中有结构上跑不了的、跑了的都绿时退它，有红批次仍退 1。'
        '**不是等不完，重排也没用**，改节点或参数才行。'
        '能跑的节点只是一时不可用（不健康、槽被别人占、worker 报内存暂缺）累计满 10 分钟的不归这里，退 75',
    '`DIST ...: NOT RUN - no node can run it: ...` / '
        '`DIST TEST VERDICT: NOT RUN - no node can run N of M suite(s) ...`',
  ),
  HeavyExitCode(
    kHeavyTreeChangedExit,
    '命令退 0，但运行结束时工作树内容与开始时不同（或已无法取指纹）：**无结论，不算绿**，'
        '不进绿结果缓存；别人不改这棵树时重跑',
    '`heavy: the working tree changed while <命令> ran ...`',
  ),
  HeavyExitCode(
    kHeavyTreeGoneExit,
    '运行结束时起跑的 checkout（或其 `.git`）已不在：**判失败**，'
        '不管命令自己说了什么，不进缓存',
    '`heavy: the checkout <路径> is gone ...`',
  ),
  HeavyExitCode(
    kHeavyHopelessExit,
    '`--wait-max-min` 到点或预测等不完（含 worktree 锁 / 原生库锁的等待），'
        '或分布式作业里能跑的节点都一时不可用（不健康、槽被别人占、worker 报内存暂缺）'
        '累计满 10 分钟（test 作业：没跑的 suite 全是这种、跑了的都绿）；没跑，'
        '可以稍后重排',
    '`gives up now: predicted to wait about N more min` / '
        '`not admitted after N s` / `DIST ...: NOT RUN - no node was available: ...` / '
        '`DIST TEST VERDICT: NOT RUN - no node was available for N of M suite(s) ...`',
  ),
  HeavyExitCode(
    kHeavyIdleExit,
    '整棵树 30 分钟无 CPU（挂死）',
    '`heavy: <命令>: nothing this run started used any CPU time for 30 min '
        '...`',
  ),
  HeavyExitCode(
    kHeavyCallerGoneExit,
    '调用方已不在',
    '`heavy: the caller is gone (...)` / `whoever started this run is gone '
        '...`',
  ),
  HeavyExitCode(
    kHeavySupersededExit,
    '被同目录同命令的新提交接替',
    '`superseded by a newer run of the same command`',
  ),
  HeavyExitCode(
    kHeavyTimedOutExit,
    '`--max-minutes` 到点',
    '`heavy: <命令> still running after N min; killing it` / '
        '`VERDICT: FAILED - over the N min limit`',
  ),
  HeavyExitCode(
    kHeavyCannotStartExit,
    '命令起不来 / 找不到',
    '`heavy: cannot start ...`',
  ),
  HeavyExitCode(
    kHeavyInterruptedExit,
    '作业被 Ctrl-C',
    '`heavy: interrupted; ending <命令>`',
  ),
];

/// The markdown table docs/agent/heavy-lease.md §5 carries, from
/// [kHeavyExitCodes] (no leading indentation; the doc indents it two
/// spaces under its list item).
String renderHeavyExitCodeTable() {
  final StringBuffer b = StringBuffer()
    ..writeln('| 码 | 含义 | 末行 / 输出 |')
    ..writeln('|---|---|---|');
  for (final HeavyExitCode c in kHeavyExitCodes) {
    b.writeln('| ${c.code} | ${c.meaning} | ${c.lastLine} |');
  }
  return b.toString();
}
