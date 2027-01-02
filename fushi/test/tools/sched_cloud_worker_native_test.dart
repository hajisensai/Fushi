@TestOn('linux')
library;

import 'package:test/test.dart';

import 'sched_cloud_worker_test.dart'
    show CloudWorkerPart, schedCloudWorkerTests;

/// 编好的原生库在各台之间怎么传。
void main() => schedCloudWorkerTests(CloudWorkerPart.native);
