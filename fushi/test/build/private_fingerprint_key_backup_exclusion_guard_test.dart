import 'dart:io';

import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:test/test.dart';
import 'package:xml/xml.dart';

/// 内容指纹的本机密钥不随 Android 系统备份 / 设备迁移走：两份规则三处都排除，路径取登记表。
void main() {
  test('backup rules exclude the private fingerprint key', () {
    XmlElement root(String name) => XmlDocument.parse(
      File('android/app/src/main/res/xml/$name').readAsStringSync(),
    ).rootElement;
    expect(EngineStorageArea.privateFingerprintKey.root, StorageRootId.support);
    final String path = EngineStorageArea.privateFingerprintKey.relativePath;
    bool excludes(XmlElement section) => section
        .findElements('exclude')
        .any(
          (XmlElement e) =>
              e.getAttribute('domain') == 'file' &&
              e.getAttribute('path') == path,
        );

    final XmlElement legacy = root('backup_rules.xml');
    expect(legacy.name.local, 'full-backup-content');
    expect(excludes(legacy), isTrue, reason: 'backup_rules.xml');
    final XmlElement modern = root('data_extraction_rules.xml');
    for (final String section in <String>['cloud-backup', 'device-transfer']) {
      expect(
        excludes(modern.findElements(section).single),
        isTrue,
        reason: section,
      );
    }
  });
}
