@TestOn('vm')
library;

import 'package:test/test.dart';

import 'sched_cloud_test.dart' show SchedCloudPart, schedCloudTests;

/// 本机这一端：信箱仓库的读写、锁与收拾。
void main() => schedCloudTests(SchedCloudPart.mailbox);
