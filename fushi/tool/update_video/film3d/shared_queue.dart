// 打印公用调度器此刻的状态（节点、在跑的、排队的）；公用调度器没开就打印 none。
//
// 录屏要先看有没有别人在用机器。不能用 `heavy.dart --status`：本工作树自己的私有调度器没开时，
// 它只说一句没有调度器在跑，不会提公用的那个，看着像空闲，其实别的任务正跑着。
import 'dart:io';

import '../../sched/sched_client.dart';
import '../../test_flow/heavy_job.dart' show heavyStateDir;

Future<void> main() async {
  final SchedClient? shared = await schedDelegateExisting(heavyStateDir());
  if (shared == null) {
    stdout.writeln('none');
    return;
  }
  try {
    (await shared.status()).lines.forEach(stdout.writeln);
  } finally {
    await shared.close();
  }
}
