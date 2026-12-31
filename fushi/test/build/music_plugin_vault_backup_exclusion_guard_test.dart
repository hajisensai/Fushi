import 'dart:io';

import 'package:xml/xml.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:test/test.dart';

/// 音乐插件凭据（`<support>/music_plugins/.credentials/` 的密文，与 flutter_secure_storage 里的
/// 数据密钥）不随 Android 自动备份 / 设备迁移走：两份备份规则必须同步排除它们，且排除的路径
/// 必须跟着 AppModel 里插件根目录的名字走。
void main() {
  String read(String p) => File(p).readAsStringSync().replaceAll('\r\n', '\n');

  test('插件根目录仍是 <数据库目录>/music_plugins', () {
    // 目录从登记表取：support 根（Android 上即 `files/`）下的 music_plugins 区域。
    expect(
      read('lib/src/models/music_host.dart'),
      contains(
        'AppStorageArea.musicPlugins.pathUnder(_context.databaseDirectory.path)',
      ),
    );
    expect(AppStorageArea.musicPlugins.root, StorageRootId.support);
    expect(AppStorageArea.musicPlugins.relativePath, 'music_plugins');
  });

  test('Android 两份备份规则都排除凭据保险库', () {
    final List<(String, String)> rules = <(String, String)>[
      ('file', '${AppStorageArea.musicPlugins.relativePath}/.credentials/'),
      ('sharedpref', 'FlutterSecureStorage.xml'),
      ('sharedpref', 'FlutterSecureKeyStorage.xml'),
    ];
    final String legacy = read('android/app/src/main/res/xml/backup_rules.xml');
    final String modern = read(
      'android/app/src/main/res/xml/data_extraction_rules.xml',
    );
    final XmlElement root = XmlDocument.parse(modern).rootElement;
    for (final XmlElement scope in <XmlElement>[
      XmlDocument.parse(legacy).rootElement,
      root.findElements('cloud-backup').single,
      root.findElements('device-transfer').single,
    ]) {
      final Set<(String?, String?)> exclusions = scope
          .findElements('exclude')
          .map(
            (XmlElement e) =>
                (e.getAttribute('domain'), e.getAttribute('path')),
          )
          .toSet();
      expect(exclusions, containsAll(rules), reason: scope.name.local);
    }
  });
}
