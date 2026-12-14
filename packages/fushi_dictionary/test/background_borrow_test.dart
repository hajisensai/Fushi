import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart';

/// 引擎 isolate 借出句柄的后台作业账本（[BackgroundBorrowLedger]）：释放映射 = 销毁
/// 句柄后等账本 [BackgroundBorrowLedger.settled]。
///
/// 句柄的 retain / release 现在全在引擎 isolate 里（`_EngineOwner._lend`），真句柄上
/// 的次序由 `background_tokenize_native_test.dart` / `corpus_terms_native_test.dart` /
/// `dict_format_upgrade_native_test.dart` 在真原生库上验；原生侧的引用计数与读写锁由
/// ctest `handle_lifecycle_concurrency_test` 验。这里钉账本自己的两条契约。
void main() {
  test('settled 等此刻已登记的作业；作业抛异常也不卡住', () async {
    final BackgroundBorrowLedger ledger = BackgroundBorrowLedger();
    final Completer<int> ok = Completer<int>();
    final Completer<int> bad = Completer<int>();
    unawaited(ledger.track<int>(ok.future));
    unawaited(ledger.track<int>(bad.future).catchError((Object _) => 0));
    expect(ledger.inFlight, 2);
    bool settled = false;
    final Future<void> settle = ledger.settled().then((_) => settled = true);
    await pumpEventQueue();
    expect(settled, isFalse);
    ok.complete(1);
    bad.completeError(StateError('job failed'));
    await settle.timeout(const Duration(seconds: 5));
    expect(ledger.inFlight, 0);
  });

  test('settled 不等它开始之后才登记的作业', () async {
    final BackgroundBorrowLedger ledger = BackgroundBorrowLedger();
    final Completer<int> before = Completer<int>();
    final Completer<int> after = Completer<int>();
    unawaited(ledger.track<int>(before.future));
    final Future<void> settle = ledger.settled();
    unawaited(ledger.track<int>(after.future));
    before.complete(1);
    await settle.timeout(const Duration(seconds: 5));
    expect(ledger.inFlight, 1, reason: '后登记的那个还在跑，不拖住这次释放');
    after.complete(2);
    await ledger.settled();
    expect(ledger.inFlight, 0);
  });

  test('没有在跑的作业时 settled 立刻完成', () async {
    await BackgroundBorrowLedger().settled().timeout(
      const Duration(seconds: 1),
    );
  });
}
