import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fushi/src/media/privacy/media_lock_auth.dart'
    show MediaLockThrottle;
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/data_root_provenance.dart';
import 'package:fushi/src/storage/secure_storage_file.dart';
import 'package:fushi/src/storage/storage_entity_identity.dart';

/// 持久记下「忘记过全部密码」：清除时够不着的旧文件（移动盘没插）以后合并时会丢掉里面的
/// 密码，不会自己回来。必须先于清除；记不下来就抛，调用方不得当作已经清除。
Future<void> recordArchivePasswordsForgotten() async {
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  if (!await prefs.setBool(archivePasswordsForgottenPrefKey, true)) {
    throw const FileSystemException('cannot record the request');
  }
}

/// 用户要忘掉记住的压缩包密码：清掉加密存储**旧文件**里的。插件只管现用那一份，旧版误搬后
/// 没能合并回来的（BUG-6372）还留在数据根或平台目录里，不处理的话密码还在盘上。
///
/// 返回清掉几个，以及 `kept`：解不开、删不掉、或那个位置这次读不到的——不能当作没有，由
/// 调用方告诉用户。
Future<({int cleared, List<String> kept})>
forgetArchivePasswordsInLeftovers() async {
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  final Directory platform = await AppPaths.platformSupportRootDirectory();
  final String live = AppStorageArea.secureStorage.pathUnder(platform.path);
  final String? configured = prefs.getString(AppPaths.dataRootPrefKey);
  final Set<String> roots = <String>{
    if (configured != null && configured.trim().isNotEmpty)
      p.join(configured, AppPaths.dataRootSupportChild),
    ...DataRootProvenance(prefs).knownSupportRoots,
  };
  int cleared = 0;
  final List<String> kept = <String>[];
  // 恢复途中被杀留下的暂存目录：里面只会是半成品，原件还在别处，整个删掉。
  final String staging = AppStorageArea.platformFixedRestore.pathUnder(
    platform.path,
  );
  try {
    if (await Directory(staging).exists()) {
      await Directory(staging).delete(recursive: true);
    }
  } on FileSystemException {
    kept.add(AppStorageArea.secureStorage.pathUnder(staging));
  }
  for (final (String root, List<FileSystemEntity>? entries)
      in <(String, List<FileSystemEntity>?)>[
        (platform.path, await _list(platform.path)),
        for (final String root in roots) (root, await _listSupportRoot(root)),
      ]) {
    if (entries == null) {
      kept.add(AppStorageArea.secureStorage.pathUnder(root));
      continue;
    }
    for (final FileSystemEntity e in entries) {
      if (platformFixedAreaOf(p.basename(e.path)) !=
              AppStorageArea.secureStorage ||
          p.equals(e.path, live)) {
        continue;
      }
      final int? removed = await _forgetIn(e, live);
      if (removed == null) {
        kept.add(e.path);
      } else {
        cleared += removed;
      }
    }
  }
  return (cleared: cleared, kept: kept);
}

/// 列 [directory] 的顶层；列不出来（不存在、没权限、断开的网络盘限时没回应）为 null。
Future<List<FileSystemEntity>?> _list(String directory) async {
  try {
    return await Directory(
      directory,
    ).list(followLinks: false).toList().timeout(const Duration(seconds: 2));
  } on FileSystemException {
    return null;
  } on TimeoutException {
    return null;
  }
}

/// 列某个数据根的 support 目录。空表 = 确认没有这个目录；null = 不知道。`exists()` 对没接上的
/// 盘、没权限的目录同样答 false，所以只有上一级列得出来、里面又没有它，才算确认没有。
Future<List<FileSystemEntity>?> _listSupportRoot(String support) async {
  final List<FileSystemEntity>? siblings = await _list(p.dirname(support));
  if (siblings == null) return null;
  return siblings.any((FileSystemEntity e) => p.equals(e.path, support))
      ? _list(support)
      : const <FileSystemEntity>[];
}

/// 从 [entity] 里删掉记住的压缩包密码，返回删了几个；解不开 / 删不掉为 null。它就是现用的
/// [live]（链接过去的）时不动，插件已经清过了。剩下的若只有隐私锁的冷却记录（合并时本来就作废），整个文件一起删。
Future<int?> _forgetIn(FileSystemEntity entity, String live) async {
  final SecureStorageFileCodec? codec = SecureStorageFileCodec.forPlatform();
  try {
    if (await File(live).exists() &&
        await isSameStorageEntity(entity.path, live)) {
      return 0;
    }
    if (entity is! File || codec == null) return null;
    final Map<String, String>? entries = codec.decode(
      await entity.readAsBytes(),
    );
    if (entries == null) return null;
    final Map<String, String> rest = <String, String>{
      for (final MapEntry<String, String> e in entries.entries)
        if (!e.key.startsWith(archivePasswordKeyPrefix)) e.key: e.value,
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
