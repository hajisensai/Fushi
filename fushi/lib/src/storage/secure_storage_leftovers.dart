import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:fushi/src/media/privacy/media_lock_auth.dart'
    show MediaLockThrottle;
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/data_root_provenance.dart';
import 'package:fushi/src/storage/platform_fixed_restore.dart';
import 'package:fushi/src/storage/secure_storage_file.dart';

/// 清掉加密存储**旧文件**里以 [keyPrefix] 开头的键：插件只管现用那一份，旧版误搬后没能合并
/// 回来的（BUG-6372）还留在数据根或平台目录里。用户说「忘掉」时不能漏掉它们，否则密码还在
/// 盘上，之后合并成功还会自己回来。
///
/// 返回清掉几个键，以及解不开、动不了的文件（`kept`）：不知道里面是什么，不删，由调用方告诉
/// 用户还有这一份。数据根所在的盘没接上时也列出来。
Future<({int cleared, List<String> kept})> forgetSecretsInLeftovers({
  required String keyPrefix,
}) async {
  final Directory platform = await AppPaths.platformSupportRootDirectory();
  final String live = AppStorageArea.secureStorage.pathUnder(platform.path);
  final DataRootProvenance provenance = await DataRootProvenance.load();
  final Set<String> roots = <String>{
    platform.path,
    (await AppPaths.supportRootDirectory()).path,
    ...provenance.knownSupportRoots,
  };
  int cleared = 0;
  final List<String> kept = <String>[];
  for (final String root in roots) {
    final String expected = AppStorageArea.secureStorage.pathUnder(root);
    try {
      if (!await _exists(root)) {
        if (!await _exists(p.rootPrefix(root))) kept.add(expected);
        continue;
      }
      await for (final FileSystemEntity e in Directory(
        root,
      ).list(followLinks: false)) {
        if (platformFixedAreaOf(p.basename(e.path)) !=
            AppStorageArea.secureStorage) {
          continue;
        }
        if (p.equals(e.path, live) ||
            (await File(live).exists() &&
                await isSameStorageEntity(e.path, live))) {
          continue;
        }
        final int? removed = await _forgetIn(e, keyPrefix);
        if (removed == null) {
          kept.add(e.path);
        } else {
          cleared += removed;
        }
      }
    } on FileSystemException {
      kept.add(expected);
    }
  }
  return (cleared: cleared, kept: kept);
}

/// 数据根可能在断开的网络盘上，不能一直等。
Future<bool> _exists(String directory) => Directory(
  directory,
).exists().timeout(const Duration(seconds: 2), onTimeout: () => false);

/// 从 [entity] 里删掉以 [prefix] 开头的键，返回删了几个；解不开 / 删不掉为 null。剩下的若
/// 只有隐私锁的冷却记录（合并时本来就作废），整个文件一起删。
Future<int?> _forgetIn(FileSystemEntity entity, String prefix) async {
  final SecureStorageFileCodec? codec = SecureStorageFileCodec.forPlatform();
  if (entity is! File || codec == null) return null;
  try {
    final Map<String, String>? entries = codec.decode(
      await entity.readAsBytes(),
    );
    if (entries == null) return null;
    final Map<String, String> rest = <String, String>{
      for (final MapEntry<String, String> e in entries.entries)
        if (!e.key.startsWith(prefix)) e.key: e.value,
    };
    if (rest.keys.every((String k) => k == MediaLockThrottle.storageKey)) {
      await entity.delete();
    } else if (rest.length < entries.length) {
      final File next = File('${entity.path}.tmp');
      await next.writeAsBytes(codec.encode(rest), flush: true);
      await next.rename(entity.path);
    }
    return entries.length - rest.length;
  } on FileSystemException {
    return null;
  }
}
