@TestOn('vm')
library;

import 'package:test/test.dart';

import 'sched_cloud_test.dart' show SchedCloudPart, schedCloudTests;

/// 本机这一端：机器来去时进行中的步骤，与快照。
void main() => schedCloudTests(SchedCloudPart.steps);
