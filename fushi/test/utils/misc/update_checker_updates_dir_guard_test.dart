import 'dart:io';

import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/flatpak_updater.dart';
import 'package:fushi/src/utils/misc/platform_updater.dart';
import 'package:test/test.dart';

/// BUG-4118：更新清理会删掉 updates 目录里所有不是临时文件的条目，所以这个目录必须
/// 只属于 Fushi。非 Windows 以前直接用系统临时根（Linux `/tmp`、未沙盒 macOS 的共享
/// 临时目录），Steam Deck 上实测清理去删 `/tmp/sddm-auth-*`。
///
/// 目录落在哪个存储区域是安装器的事实（[PlatformUpdater.updateDownloadsArea]）：
/// Windows 安装器在本进程退出后还读着安装包，落平台 support 根；其余落本 app 专属的
/// 缓存根。
void main() {
  final String source = File(
    'lib/src/utils/misc/platform_updater.dart',
  ).readAsStringSync();

  String updatesDirFunction() {
    final int start = source.indexOf(
      'Future<Directory> updatesDirectoryForCurrentPlatform()',
    );
    expect(start, isNot(-1));
    final int end = source.indexOf(';\n', start);
    return source.substring(start, end);
  }

  test('updates dir never resolves to a shared temp root', () {
    final String body = updatesDirFunction();
    expect(body, isNot(contains('getTemporaryDirectory')));
    expect(body, isNot(contains('tempRootDirectory')));
    expect(body, isNot(contains('systemTemp')));
    expect(
      body.replaceAll(RegExp(r'\s+'), ' '),
      contains(
        'AppPaths.areaDirectory(updaterForCurrentPlatform().updateDownloadsArea)',
      ),
    );
  });

  test('each installer names its own area; both are app-only updates dirs', () {
    expect(
      WindowsUpdater().updateDownloadsArea,
      AppStorageArea.updateDownloads,
    );
    for (final PlatformUpdater updater in <PlatformUpdater>[
      AndroidUpdater(),
      MacUpdater(),
      IosUpdater(),
      UnsupportedUpdater(),
      FlatpakUpdater(
        installation: const FlatpakInstallation(
          appId: 'app.fushi.reader',
          branch: 'stable',
        ),
      ),
    ]) {
      expect(
        updater.updateDownloadsArea,
        AppStorageArea.updateDownloadsCache,
        reason: '${updater.runtimeType}',
      );
    }
    // 登记表里这两个区域的落点：非 Windows 在本 app 专属的缓存根（不是共享临时根），
    // 两个都是根下的 `updates` 子目录。
    expect(AppStorageArea.updateDownloadsCache.root, StorageRootId.appCache);
    expect(AppStorageArea.updateDownloadsCache.relativePath, 'updates');
    expect(AppStorageArea.updateDownloads.root, StorageRootId.platformSupport);
    expect(AppStorageArea.updateDownloads.relativePath, 'updates');
  });
}
