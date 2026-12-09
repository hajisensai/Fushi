import 'dart:io';

import 'package:test/test.dart';

/// Source-scan guard: every home-screen widget receiver in the Android
/// manifest must require `android.permission.BIND_APPWIDGET`.
///
/// Widget receivers have to be `exported="true"` so the system's
/// AppWidgetService can deliver `APPWIDGET_UPDATE` / `_OPTIONS_CHANGED` /
/// `_DELETED`. Without a sender permission any installed app can also send
/// them forged broadcasts (SonarCloud xml:S5322). `BIND_APPWIDGET` is a
/// signature|privileged permission the system holds, and same-UID senders
/// (Glance `updateAll` from the app itself) pass the check regardless, so the
/// permission closes the hole without changing behaviour. A new widget
/// receiver added without it turns this test red.
void main() {
  // Tests run with CWD = `fushi/`.
  final File manifestFile = File('android/app/src/main/AndroidManifest.xml');

  test('every APPWIDGET_UPDATE receiver requires BIND_APPWIDGET', () {
    expect(manifestFile.existsSync(), isTrue);
    final String manifest = manifestFile.readAsStringSync();

    final RegExp receiver = RegExp(
      r'<receiver\b([^>]*)>(.*?)</receiver>',
      dotAll: true,
    );
    final RegExp name = RegExp(r'android:name="([^"]+)"');
    final List<String> widgetReceivers = <String>[];
    final List<String> missing = <String>[];
    for (final RegExpMatch m in receiver.allMatches(manifest)) {
      final String attributes = m.group(1)!;
      final String body = m.group(2)!;
      if (!body.contains('android.appwidget.action.APPWIDGET_UPDATE')) {
        continue;
      }
      final String receiverName =
          name.firstMatch(attributes)?.group(1) ?? '<unnamed>';
      widgetReceivers.add(receiverName);
      if (!attributes.contains(
        'android:permission="android.permission.BIND_APPWIDGET"',
      )) {
        missing.add(receiverName);
      }
    }

    expect(
      widgetReceivers,
      isNotEmpty,
      reason: 'the manifest declares home-screen widget receivers',
    );
    expect(
      missing,
      isEmpty,
      reason:
          'exported widget receivers must declare '
          'android:permission="android.permission.BIND_APPWIDGET" '
          'so only the system can send them APPWIDGET_* broadcasts',
    );
  });
}
