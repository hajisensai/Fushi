import 'dart:io';

import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:test/test.dart';

/// BUG-4118：更新清理会删掉 updates 目录里所有不是临时文件的条目，所以这个目录必须
/// 只属于 Fushi。非 Windows 以前直接用系统临时根（Linux `/tmp`、未沙盒 macOS 的共享
/// 临时目录），Steam Deck 上实测清理去删 `/tmp/sddm-auth-*`。
void main() {
  final String source = File(
    'lib/src/utils/misc/update_checker_download.dart',
  ).readAsStringSync();

  String updatesDirFunction() {
    final int start = source.indexOf(
      'Future<Directory> _updatesDirectoryForCurrentPlatform()',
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
  });

  test(
    'non-Windows uses the app-only cache dir, always in an updates child',
    () {
      // 目录从登记表取：非 Windows 是 updateDownloadsCache，Windows 是 updateDownloads。
      final String body = updatesDirFunction();
      expect(body, contains('AppPaths.areaDirectory('));
      expect(
        body.replaceAll(RegExp(r'\s+'), ' '),
        contains(
          'Platform.isWindows ? AppStorageArea.updateDownloads '
          ': AppStorageArea.updateDownloadsCache',
        ),
      );
      // 登记表里这两个区域的落点：非 Windows 在本 app 专属的缓存根（不是共享临时根），
      // 两个平台都是根下的 `updates` 子目录。
      expect(AppStorageArea.updateDownloadsCache.root, StorageRootId.appCache);
      expect(AppStorageArea.updateDownloadsCache.relativePath, 'updates');
      expect(
        AppStorageArea.updateDownloads.root,
        StorageRootId.platformSupport,
      );
      expect(AppStorageArea.updateDownloads.relativePath, 'updates');
    },
  );
}
