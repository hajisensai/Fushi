import 'sched_daemon_test.dart' show SchedDaemonPart, schedDaemonTests;

/// 交来的作业，与守护进程换代、收尾。
void main() => schedDaemonTests(SchedDaemonPart.jobs);
