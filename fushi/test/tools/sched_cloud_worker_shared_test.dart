@TestOn('linux')
library;

import 'package:test/test.dart';

import 'sched_cloud_worker_test.dart'
    show CloudWorkerPart, schedCloudWorkerTests;

/// 几台调度器共用一个信箱。
void main() => schedCloudWorkerTests(CloudWorkerPart.shared);
