// tests-for-changes: tool/cloud_session/*
@TestOn('vm')
@Timeout(Duration(minutes: 3))
library;

import 'package:test/test.dart';

import 'sched_session_queue_test.dart'
    show SessionQueuePart, schedSessionQueueTests;

/// 没人受理、推送迟到落地、读不到信箱。
void main() => schedSessionQueueTests(SessionQueuePart.unanswered);
