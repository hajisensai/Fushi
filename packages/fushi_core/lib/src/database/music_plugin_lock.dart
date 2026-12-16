import 'dart:io';

/// 只留在本机的插件锁。标记独立于包目录和启停设置，升级不会将其抹掉。
abstract final class MusicPluginLock {
  static const String directory = 'music_plugins';
  static const String _prefix = '.locked-';

  static File marker(Directory root, String id) =>
      File('${root.path}/$_prefix$id');

  static Set<String> lockedIdsIn(Directory root) {
    try {
      return <String>{
        for (final FileSystemEntity entry in root.listSync(followLinks: false))
          if (entry is File && entry.uri.pathSegments.last.startsWith(_prefix))
            entry.uri.pathSegments.last.substring(_prefix.length),
      };
    } on PathNotFoundException {
      return <String>{};
    }
  }
}
