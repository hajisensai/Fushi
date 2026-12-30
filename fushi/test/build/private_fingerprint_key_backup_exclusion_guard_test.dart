import 'dart:io';

import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:test/test.dart';

/// 内容指纹的本机密钥不随 Android 系统备份 / 设备迁移走：两份规则三处都排除，路径取登记表。
void main() {
  test('backup rules exclude the private fingerprint key', () {
    String read(String name) =>
        File('android/app/src/main/res/xml/$name').readAsStringSync();
    expect(EngineStorageArea.privateFingerprintKey.root, StorageRootId.support);
    final String rule =
        '<exclude domain="file" '
        'path="${EngineStorageArea.privateFingerprintKey.relativePath}" />';
    final String modern = read('data_extraction_rules.xml');
    expect(read('backup_rules.xml'), contains(rule));
    for (final String section in <String>['cloud-backup', 'device-transfer']) {
      expect(
        modern.substring(
          modern.indexOf('<$section>'),
          modern.indexOf('</$section>'),
        ),
        contains(rule),
      );
    }
  });
}
