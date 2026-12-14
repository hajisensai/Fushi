/// 用全应用 `modelAssets` 的 widget 测试：每个用例结束时安装必须都已收尾。
///
/// 安装归进程（不归页面 / ProviderContainer），一个用例没下完的那份会留到同一文件
/// 的下一个用例里，让下一个用例的「下载」挂到它上面去。
///
/// 收尾只能在用例体里做：widget 测试的安装跑在 `testWidgets` 的 FakeAsync 区里，
/// 用例结束后没人再推那个区的微任务 / 定时器，`tearDown` 里 `await
/// modelAssets.cancel(id)` 等的是永远不会来的收尾——用例卡满 10 分钟超时，看不出
/// 是谁没收尾。所以这里不替用例取消，只查：用例结束时还有安装在跑就当场红，并
/// 写明是哪一份，让用例自己在体内关下载流 / 取消并 pump 到收尾。
///
/// 假服务转发脚本化的下载流时逐个 `await for` + `yield`，不要 `yield*`：管理器以
/// `cancelOnError: true` 订阅安装流（出错先等安装方收尾再报错），而 FakeAsync
/// 里 async* 的 `yield*` 取消收尾永远等不到，错误就永远到不了管理器——安装卡在
/// 「下载中」，用例看到的是按钮不回来，再往后就是 `close()` 挂满 10 分钟。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/model_assets/app_model_assets.dart';

/// 在 `main()` 开头调一次。
void expectModelAssetsIdleAfterEachTest() {
  tearDown(() {
    final List<String> live = modelAssets.installingIds;
    expect(
      live,
      isEmpty,
      reason:
          '用例结束时这些安装还在跑：在用例体里关掉下载流或 cancel 后 pump 到收尾'
          '（tearDown 里等不到 FakeAsync 区里的收尾）',
    );
  });
}
