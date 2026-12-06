// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/*
// tests-for-changes: packages/*/lib/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// BUG-5624 — inside the Flatpak the session bus is xdg-dbus-proxy with
/// `--filter`. On the bus driver (`org.freedesktop.DBus`) it lets through only
/// its own allowlist (Hello, AddMatch / RemoveMatch, GetId, GetNameOwner,
/// NameHasOwner, ListNames, …) and answers everything else with
/// `org.freedesktop.DBus.Error.AccessDenied`. `org.freedesktop.DBus.Peer` is
/// not on it: `DBusClient.ping()` / `getMachineId()` with no destination go to
/// the bus driver and are refused. The GlobalShortcuts portal client used
/// `ping()` as its match-rule barrier, so every portal bind in the Flatpak
/// failed and app-outside hotkeys never worked there.
///
/// Measured with xdg-dbus-proxy on Ubuntu (`--filter
/// --talk=org.freedesktop.portal.*`): Peer.Ping → AccessDenied; GetId,
/// GetNameOwner, AddMatch → answered.
///
/// The guard: no app code that ships in the Flatpak (`fushi/lib`,
/// `packages/*/lib`) calls the Peer interface over package:dbus. A barrier or
/// liveness check goes through an allowlisted bus-driver call (`getId()`).
void main() {
  final RegExp peerCall = RegExp(
    r'''\.(ping|getMachineId)\s*\(|['"]org\.freedesktop\.DBus\.Peer['"]''',
  );

  List<String> offendersIn(String source) {
    final List<String> hits = <String>[];
    final List<String> lines = source.split('\n');
    for (int i = 0; i < lines.length; i++) {
      final String code = lines[i].split('//').first;
      if (peerCall.hasMatch(code)) hits.add('${i + 1}: ${lines[i].trim()}');
    }
    return hits;
  }

  test('the pattern catches the call that broke the Flatpak', () {
    expect(offendersIn('      await client.ping();'), hasLength(1));
    expect(
      offendersIn('  final String id = await bus.getMachineId();'),
      hasLength(1),
    );
    expect(
      offendersIn("    interface: 'org.freedesktop.DBus.Peer',"),
      hasLength(1),
    );
    expect(offendersIn('      await client.getId();'), isEmpty);
    expect(offendersIn('  // not `DBusClient.ping()`: denied'), isEmpty);
  });

  test('no D-Bus Peer calls in code shipped in the Flatpak', () {
    final List<Directory> roots = <Directory>[
      Directory('lib'),
      for (final FileSystemEntity e in Directory('../packages').listSync())
        if (e is Directory && Directory('${e.path}/lib').existsSync())
          Directory('${e.path}/lib'),
    ];
    final List<String> offenders = <String>[];
    int dbusFiles = 0;
    for (final Directory root in roots) {
      for (final FileSystemEntity f in root.listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        final String source = f.readAsStringSync();
        if (!source.contains("import 'package:dbus/")) continue;
        dbusFiles++;
        for (final String hit in offendersIn(source)) {
          offenders.add('${f.path}:$hit');
        }
      }
    }
    expect(
      dbusFiles,
      greaterThan(0),
      reason: 'scan found no package:dbus users — the roots moved',
    );
    expect(
      offenders,
      isEmpty,
      reason:
          'org.freedesktop.DBus.Peer on the bus driver is AccessDenied inside '
          'the Flatpak (xdg-dbus-proxy --filter). Use an allowlisted '
          'bus-driver call such as DBusClient.getId() (BUG-5624).',
    );
  });
}
