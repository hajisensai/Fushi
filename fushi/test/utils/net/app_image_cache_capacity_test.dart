import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/net/app_http_image.dart';

/// 网络封面的磁盘缓存：库默认只留 200 张，封面多的书架每次进去都要重新下载。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('两种构造都用 app 自己的张数上限，命名空间不变', () {
    final List<Config> configs = <Config>[
      AppImageCacheManager.configFor(null),
      AppImageCacheManager.configFor(
        JsonCacheInfoRepository(databaseName: DefaultCacheManager.key),
      ),
    ];
    for (final Config config in configs) {
      expect(config.maxNrOfCacheObjects, kAppImageCacheMaxObjects);
      expect(config.cacheKey, DefaultCacheManager.key);
    }
    expect(kAppImageCacheMaxObjects, greaterThanOrEqualTo(2000));
  });
}
