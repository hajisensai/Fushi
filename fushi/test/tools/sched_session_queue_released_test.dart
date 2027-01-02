// tests-for-changes: tool/cloud_session/*
@TestOn('vm')
@Timeout(Duration(minutes: 3))
library;

import 'package:test/test.dart';

import 'sched_session_queue_test.dart'
    show SessionQueuePart, schedSessionQueueTests;

/// 信箱断开、放手与取消。
void main() => schedSessionQueueTests(SessionQueuePart.released);
