// tests-for-changes: fushi/tool/**
// tests-for-changes: tool/**

import 'sched_urgent_test.dart' show SchedUrgentPart, schedUrgentTests;

/// 没完没了的加急活：别处的机器能跑，或机器时有时无。
void main() => schedUrgentTests(SchedUrgentPart.elsewhere);
