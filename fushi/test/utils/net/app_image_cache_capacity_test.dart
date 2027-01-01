import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/net/app_http_image.dart';

/// 网络封面的磁盘缓存：库默认只留 200 张，封面多的书架每次进去都要重新下载。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('两种构造都用 app 自己的张数上限，命名空间不变', () async {
    // Config 一构造就去要临时目录，不等它；没有插件时这个请求会在测试之后才报错。
    const MethodChannel paths = MethodChannel(
      'plugins.flutter.io/path_provider',
    );
    final Directory temp = Directory.systemTemp.createTempSync('image_cache_');
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (MethodCall _) async {
      return temp.path;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(paths, null);
      temp.deleteSync(recursive: true);
    });
    final List<Config> configs = <Config>[
      AppImageCacheManager.configFor(null),
      AppImageCacheManager.configFor(
        JsonCacheInfoRepository(databaseName: DefaultCacheManager.key),
      ),
    ];
    for (final Config config in configs) {
      expect(config.maxNrOfCacheObjects, kAppImageCacheMaxObjects);
      expect(config.cacheKey, DefaultCacheManager.key);
      await config.fileSystem.createFile('probe');
    }
    expect(kAppImageCacheMaxObjects, greaterThanOrEqualTo(2000));
  });
}
