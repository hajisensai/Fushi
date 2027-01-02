@TestOn('linux')
library;

import 'package:test/test.dart';

import 'sched_cloud_worker_test.dart'
    show CloudWorkerPart, schedCloudWorkerTests;

/// 别种机器编的库，和闲够了要不要走。
void main() => schedCloudWorkerTests(CloudWorkerPart.foreign);
