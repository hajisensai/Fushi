import 'dart:io';

import 'package:test/test.dart';

void main() {
  test('iOS declares Fushi and Anki URL schemes for AnkiMobile callbacks', () {
    final plist = File('ios/Runner/Info.plist').readAsStringSync();

    expect(plist, contains('<string>fushi</string>'));
    expect(plist, contains('<key>LSApplicationQueriesSchemes</key>'));
    expect(plist, contains('<string>anki</string>'));
  });

  test('AppDelegate exposes AnkiMobile pasteboard and URL callbacks', () {
    final src = File('ios/Runner/AppDelegate.swift').readAsStringSync();

    expect(src, contains('FushiChannelName.ankiMobile'));
    expect(src, contains('consumeInfoForAddingPasteboard'));
    expect(src, contains('net.ankimobile.json'));
    expect(src, contains('FushiChannelName.urlEvents'));
    expect(src, contains('override func application('));
    expect(src, contains('open url: URL'));
  });

  // BUG-2150：读剪贴板的前置条件不是「URL 回调到了」，而是「app 真的 active 了」。
  // iOS 只允许前台活跃的 app 读别的 app 写进通用剪贴板的内容（iOS 16+ 还要弹一次
  // 系统「允许粘贴」确认，而弹窗只有 active 的 app 能呈现），而 x-callback 回跳时
  // 系统的顺序是 willEnterForeground → application(_:open:) → didBecomeActive，
  // 也就是说 URL 回调整个跑在 .inactive 阶段。Swift 进不了 flutter test，源码守卫
  // 是这层唯一可落地的自动化。
  test('AppDelegate 等 app active 之后才读 AnkiMobile 剪贴板', () {
    final String src = File('ios/Runner/AppDelegate.swift').readAsStringSync();

    // 方法通道的 case 只许分发给带时序门的 helper——不许在这里直接读剪贴板。
    const String caseAnchor = 'case "consumeInfoForAddingPasteboard":';
    final int caseStart = src.indexOf(caseAnchor);
    expect(caseStart, greaterThan(-1), reason: '锚点漂移，守卫失效');
    final int caseEnd = src.indexOf(
      'case "beginMediaImportBackgroundTask":',
      caseStart,
    );
    expect(caseEnd, greaterThan(caseStart), reason: '找不到下一个 case，截取失败');
    final String caseBody = src.substring(
      caseStart + caseAnchor.length,
      caseEnd,
    );
    // 自检：截出来的必须真是那个 case 的 body，否则下面两条断言都变成空转。
    expect(caseBody.trim(), isNotEmpty, reason: '截出的 case body 是空的');
    expect(
      caseBody,
      contains('consumeAnkiMobilePasteboard'),
      reason: 'case 必须分发给带 active 门的 helper',
    );
    expect(
      caseBody,
      isNot(contains('UIPasteboard')),
      reason: '又在 URL 回调那一刻直接读剪贴板了——那时 app 还是 .inactive',
    );

    // 时序门本身。
    expect(src, contains('UIApplication.shared.applicationState == .active'));
    expect(src, contains('UIApplication.didBecomeActiveNotification'));
    expect(src, contains('removeObserver'));
  });

  // BUG-2150：「读不到」必须能区分「AnkiMobile 没写」与「系统不让读」——两者的下一步
  // 动作完全不同。contains(pasteboardTypes:) 只查元数据、不触发粘贴确认弹窗。
  test('AppDelegate 用非提示性探测区分 denied 与 empty', () {
    final String src = File('ios/Runner/AppDelegate.swift').readAsStringSync();

    expect(src, contains('pasteboardTypes:'));
    expect(src, contains('"denied"'));
    expect(src, contains('"empty"'));
    expect(src, contains('"status"'));
  });

  // 等 active 超时后**不能**再「尽力读一次」：非 active 下内容读不到、类型元数据
  // 却看得见，三态必落 denied——把「app 还没回到前台」谎报成「iOS 拒绝了粘贴」。
  // 超时那条路径必须回独立的 notActive（PR#1222 事后审查补修）。
  test('等 active 超时报 notActive，而不是读出一个假的 denied', () {
    final String src = File('ios/Runner/AppDelegate.swift').readAsStringSync();

    expect(src, contains('"notActive"'));

    const String anchor = 'let work = DispatchWorkItem {';
    final int at = src.indexOf(anchor);
    expect(at, greaterThan(-1), reason: '找不到超时 DispatchWorkItem，锚点失效');
    final int end = src.indexOf('\n', at + anchor.length);
    final String body = src.substring(at, end);
    // 自检：截出来的必须真是那一行，否则下面的断言变空转。
    expect(body.trim(), isNotEmpty);
    expect(
      body,
      contains('finish(false)'),
      reason: '超时路径必须以「没变成 active」的身份收尾，否则又会去读剪贴板',
    );
  });

  test('Dart startup consumes the AnkiMobile info callback', () {
    final main = File('lib/app_main.dart').readAsStringSync();
    final vm = File('lib/src/anki/anki_view_model.dart').readAsStringSync();

    final links = File(
      'lib/src/platform/incoming_fushi_link.dart',
    ).readAsStringSync();

    expect(main, contains('IosUrlEventChannel'));
    // 回调 URL 的识别在共用分类器里，main.dart 按分类结果落地。
    expect(links, contains('fushiAnkiFetchCallback'));
    expect(main, contains('case AnkiFetchIncomingLink():'));
    // BUG-2493：入口改成带往返去重的 consumeInfoForAddingReturn（URL 回调与
    // 回到前台两条路共用），裸读取只留给测试。
    expect(main, contains('consumeInfoForAddingReturn('));
    expect(main, contains('ankiViewModelProvider.notifier'));
    expect(vm, contains('Future<void> applyFetchedConfiguration()'));
    // BUG-2150：失败文案必须过本地化入口（此前是硬编码英文，中文 UI 里原样显示）。
    expect(main, contains('AnkiViewModel.localizeAnkiFetchError'));
  });

  test('Dart startup 把 AnkiMobile 的加卡回跳落进账本，而不是丢掉', () {
    final main = File('lib/app_main.dart').readAsStringSync();
    final links = File(
      'lib/src/platform/incoming_fushi_link.dart',
    ).readAsStringSync();

    // `fushi://ankiSuccess` 是 iOS 上唯一「这张卡真进库了」的信号（手册：x-success
    // 在 note is added 之后才回跳）。此前这条分支只有 `return true;`，于是
    // AnkiMobileMinedLedger 无从建立、isDuplicate 只能恒 false，✓ 永远画不出。
    expect(links, contains('fushiAnkiSuccessCallback'));
    expect(main, contains('case AnkiSuccessIncomingLink('));
    expect(main, contains('_recordAnkiMobileMinedNote('));
    expect(main, contains('AnkiMobileMinedLedger.instance.record('));
  });

  test('AnkiMobile 回跳与别的入站链接同一机制：初始化完成前只入队，就绪后再读制卡仓库', () {
    final main = File('lib/app_main.dart').readAsStringSync();
    final vm = File('lib/src/anki/anki_view_model.dart').readAsStringSync();
    // 待发队列确认送达与 infoForAdding 往返都要读由偏好派生的制卡仓库：冷启动由回跳
    // 拉起时偏好还没装载，先记进队列，根组件进入正常界面（_syncShellIntegrations）时排空。
    expect(main, contains('_pendingAnkiMobileDeliveries.add(expression)'));
    expect(main, contains('_pendingAnkiMobileInfoReturn ??= trigger'));
    final int sync = main.indexOf('void _syncShellIntegrations()');
    expect(sync, greaterThan(0));
    final String syncBody = main.substring(sync, sync + 2000);
    expect(syncBody, contains('_drainAnkiMobileDeliveries()'));
    expect(syncBody, contains('_consumeAnkiMobileInfoReturn(infoReturn)'));
    // 制卡仓库不再按「偏好装载了没有」改道。
    expect(vm, isNot(contains('isPreferencesReady')));
  });
}
