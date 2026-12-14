import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/feedback/feedback_draft_store.dart';
import 'package:fushi/src/feedback/feedback_service.dart';
import 'package:fushi/src/pages/implementations/feedback/feedback_compose_page.dart';

import '../helpers/pump_real_until.dart';

/// 等 [service] 的草稿存储里**此刻已排进来**的读写全部走完（[FeedbackDraftStore.idle]）。
///
/// 提交页打开时读草稿、进后台 / 防抖到点时写草稿，都排在同一条串行队列上：等的是队列
/// 本身，不轮询文件（会撞上写到一半的目录）、也不按轮数 / 时长猜它该好了。读写的后续
/// 微任务挂在测试 zone 里，只在 pump 时冲刷，所以经 [pumpRealUntil] 边让真实 IO 走边
/// pump。不推进假时钟：防抖定时器不会因为这里而触发。
///
/// 打开页面后先调它一次，页面的「草稿已读完」（之后的输入才会排保存）就成立了。
Future<void> drainFeedbackDraftStore(
  WidgetTester tester,
  FeedbackService service,
) async {
  bool drained = false;
  unawaited(
    service
        .draftStore()
        .then((FeedbackDraftStore store) => store.idle)
        .then((_) => drained = true),
  );
  await pumpRealUntil(
    tester,
    () => drained,
    what: '草稿存储的读写队列走完',
    realStep: const Duration(milliseconds: 10),
  );
}

/// 断言「不会落盘」之前用：把假时钟推过提交页的输入防抖（[kFeedbackDraftDebounce]），
/// 让到点的保存（若有）排进队列，再等队列走完。到这里还没写，就是真的不写——不是
/// 「等了一会儿还没看到」。
Future<void> settleFeedbackDraftDebounce(
  WidgetTester tester,
  FeedbackService service,
) async {
  await tester.pump(kFeedbackDraftDebounce);
  await drainFeedbackDraftStore(tester, service);
}
