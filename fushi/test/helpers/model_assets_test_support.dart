/// 用全应用 `modelAssets` 的 widget 测试：每个用例结束时停掉还挂着的安装。
///
/// 安装归进程（不归页面 / ProviderContainer），一个用例故意没下完的那份会留到
/// 同一文件的下一个用例里，让下一个用例的「下载」挂到它上面去。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/model_assets/app_model_assets.dart';

/// 在 `main()` 开头调一次。
void cancelModelAssetsAfterEachTest() {
  tearDown(() async {
    for (final String id in modelAssets.installingIds) {
      await modelAssets.cancel(id);
    }
  });
}
