import 'dart:io';

import 'package:test/test.dart';
import 'package:xml/xml.dart';

void main() {
  const String manifestPath = 'android/app/src/main/AndroidManifest.xml';

  const String android = 'http://schemas.android.com/apk/res/android';
  String? attribute(XmlElement node, String name) =>
      node.getAttribute(name, namespace: android);
  final XmlDocument manifest = XmlDocument.parse(
    File(manifestPath).readAsStringSync(),
  );
  final Iterable<XmlElement> activities = manifest.rootElement
      .findElements('application')
      .single
      .findElements('activity');

  test('external lookup intent-filters point to PopupDictFlutterActivity', () {
    final XmlElement popup = activities.singleWhere(
      (XmlElement node) =>
          attribute(node, 'name') == '.PopupDictFlutterActivity',
    );
    final Iterable<XmlElement> filters = popup.findElements('intent-filter');
    final Iterable<String?> actions = filters
        .expand((XmlElement filter) => filter.findElements('action'))
        .map((XmlElement action) => attribute(action, 'name'));
    expect(
      actions,
      containsAll(<String>[
        'android.intent.action.PROCESS_TEXT',
        'android.intent.action.SEND',
        'android.intent.action.TRANSLATE',
      ]),
    );
    expect(
      filters.any(
        (XmlElement filter) => filter
            .findElements('data')
            .any(
              (XmlElement data) =>
                  attribute(data, 'scheme') == 'fushi' &&
                  attribute(data, 'host') == 'lookup',
            ),
      ),
      isTrue,
    );
    expect(attribute(popup, 'process'), ':popup');
    expect(attribute(popup, 'theme'), '@style/PopupDictTheme');
    expect(attribute(popup, 'launchMode'), 'singleTop');
  });

  test('the removed native PopupDictActivity is not declared any more', () {
    expect(
      manifest.descendants.whereType<XmlElement>().map(
        (XmlElement node) => attribute(node, 'name'),
      ),
      isNot(contains('.PopupDictActivity')),
    );
  });
}
