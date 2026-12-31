import 'dart:io';

import 'package:xml/xml.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:test/test.dart';

/// Tracking plugin credentials (`<support>/tracking_plugins/.credentials/`,
/// and the data key in flutter_secure_storage) never go with Android backup
/// or device transfer: both rule files exclude them, and the path follows the
/// plugin root the app model uses. Run from `fushi/`.
void main() {
  String read(String p) => File(p).readAsStringSync().replaceAll('\r\n', '\n');

  test('the plugin root is still <database dir>/tracking_plugins', () {
    // The root comes from the registry: the tracking_plugins area under the
    // support root (`files/` on Android).
    expect(
      read('lib/src/models/app_model.dart').replaceAll(RegExp(r'\s+'), ''),
      contains(
        'AppStorageArea.trackingPlugins.pathUnder(databaseDirectory.path)',
      ),
    );
    expect(AppStorageArea.trackingPlugins.root, StorageRootId.support);
    expect(AppStorageArea.trackingPlugins.relativePath, 'tracking_plugins');
  });

  test('both Android backup rule files exclude the credential vault', () {
    final List<(String, String)> rules = <(String, String)>[
      ('file', '${AppStorageArea.trackingPlugins.relativePath}/.credentials/'),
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
