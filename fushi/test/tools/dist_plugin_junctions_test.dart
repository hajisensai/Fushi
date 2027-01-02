// Contract: on a Windows dist_test worker, worker_build.sh links the Windows
// plugins with junctions (tool/dist_test/plugin_junctions.dart) before
// `flutter build windows`, replacing links left from another pub cache, and
// without the symlink privilege the Flutter tool's own links need.
// See docs/specs/2026-10-24-distributed-unit-tests.md.

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// cmd's view of [relative] inside [cwd]: what CMake, a native program, would
/// see. Using [workingDirectory] + a relative path avoids unquoted space issues
/// when %TEMP% contains spaces.
Future<bool> _cmdSees(String cwd, String relative) async {
  final ProcessResult r = await Process.run('cmd.exe', <String>[
    '/d',
    '/c',
    'if exist $relative (exit 0) else (exit 1)',
  ], workingDirectory: cwd);
  return r.exitCode == 0;
}

/// cmd's `dir /AL` lines for the links in [dir].
Future<String> _links(String dir) async {
  final ProcessResult r = await Process.run('cmd.exe', <String>[
    '/d',
    '/c',
    'dir',
    '/AL',
    dir,
  ]);
  return '${r.stdout}';
}

/// Verifies every plugin name in [names] under [links] is a junction, working
/// even on localized Windows locales where `dir /AL` does not print `<JUNCTION>`.
Future<void> _expectJunctions(
  String links,
  List<String> names,
  String dirOutput,
) async {
  if (RegExp('<JUNCTION>').allMatches(dirOutput).length == names.length) return;
  for (final String name in names) {
    final ProcessResult ps = await Process.run(
      'powershell.exe',
      <String>[
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r'(Get-Item -LiteralPath $env:FUSHI_LINK -Force).LinkType',
      ],
      environment: <String, String>{
        ...Platform.environment,
        'FUSHI_LINK': '$links\\$name',
      },
    );
    expect(
      '${ps.stdout}'.trim(),
      'Junction',
      reason:
          'link=$name\ndir /AL:\n$dirOutput\nLinkType:\n${ps.stdout}${ps.stderr}',
    );
  }
}

/// plugin_junctions.dart as worker_build.sh runs it. runInShell: the SDK's
/// dart on PATH may be dart.bat, which CreateProcess cannot start.
Future<ProcessResult> _junctions(String app) => Process.run('dart', <String>[
  'tool/dist_test/plugin_junctions.dart',
  app,
], runInShell: true);

void main() {
  late Directory root;
  late String app;
  late String links;

  setUp(() {
    root = Directory.systemTemp.createTempSync('dist_plugin_junctions_');
    app = '${root.path}\\app';
    links = '$app\\windows\\flutter\\ephemeral\\.plugin_symlinks';
    for (final String p in <String>['alpha', 'beta']) {
      Directory('${root.path}\\cache\\$p\\windows').createSync(recursive: true);
    }
    Directory(links).createSync(recursive: true);
    File('$app\\.flutter-plugins-dependencies').writeAsStringSync(
      jsonEncode(<String, Object?>{
        'plugins': <String, Object?>{
          'windows': <Object?>[
            for (final String p in <String>['alpha', 'beta'])
              <String, Object?>{
                'name': p,
                // As pub writes it: a trailing separator.
                'path': '${root.path}\\cache\\$p\\',
                'native_build': true,
                'dependencies': <Object?>[],
              },
          ],
        },
      }),
    );
  });

  tearDown(() async {
    // Links first, with rmdir: a recursive delete must never reach through
    // one into what it points to.
    if (Directory(links).existsSync()) {
      for (final FileSystemEntity e in Directory(
        links,
      ).listSync(followLinks: false)) {
        await Process.run('cmd.exe', <String>['/d', '/c', 'rmdir', e.path]);
      }
    }
    root.deleteSync(recursive: true);
  });

  test(
    'links every Windows plugin with a junction, replacing a stale link',
    () async {
      // A link an earlier pub get left, pointing at a directory that must
      // survive its removal.
      Directory('${root.path}\\stale\\windows').createSync(recursive: true);
      File('${root.path}\\stale\\keep').writeAsStringSync('keep');
      final ProcessResult mk = await Process.run('cmd.exe', <String>[
        '/d',
        '/c',
        'mklink',
        '/J',
        '$links\\alpha',
        '${root.path}\\stale',
      ]);
      if (mk.exitCode != 0) {
        markTestSkipped(
          'this Windows node cannot create directory junctions in temp dir '
          '(exit ${mk.exitCode}): ${'${mk.stdout}${mk.stderr}'.trim()}',
        );
        return;
      }
      if (!await _cmdSees(links, r'alpha\windows')) {
        markTestSkipped(
          'this Windows session cannot traverse junctions it creates '
          '(e.g. RedirectionGuard enforced)',
        );
        return;
      }

      final ProcessResult r = await _junctions(app);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');

      final String dir = await _links(links);
      await _expectJunctions(links, const <String>['alpha', 'beta'], dir);
      expect(
        dir.toLowerCase(),
        contains('${root.path}\\cache\\alpha]'.toLowerCase()),
      );
      expect(dir.toLowerCase(), isNot(contains('stale')));
      for (final String p in <String>['alpha', 'beta']) {
        expect(await _cmdSees(links, '$p\\windows'), isTrue, reason: p);
      }
      expect(File('${root.path}\\stale\\keep').readAsStringSync(), 'keep');
    },
    skip: Platform.isWindows ? false : 'junctions are Windows only',
  );

  test('refuses a plugin name that is not a plain identifier', () async {
    File('$app\\.flutter-plugins-dependencies').writeAsStringSync(
      jsonEncode(<String, Object?>{
        'plugins': <String, Object?>{
          'windows': <Object?>[
            <String, Object?>{
              'name': r'..\escape',
              'path': '${root.path}\\cache\\alpha\\',
            },
          ],
        },
      }),
    );
    final ProcessResult r = await _junctions(app);
    expect(r.exitCode, 1);
    expect('${r.stderr}', contains('bad plugin name'));
    expect(Directory(links).listSync(), isEmpty);
  }, skip: Platform.isWindows ? false : 'junctions are Windows only');
}
