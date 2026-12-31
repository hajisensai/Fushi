// tool/dist_test/worker_build.sh run for real under bash with a stand-in
// Gradle: a build that stopped only because a dependency's download broke off
// goes on in the same checkout, any other failure is red at once (BUG-6970).
// tests-for-changes: fushi/tool/dist_test/**
@TestOn('!windows')
library;

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/dist_worker_checkout.dart';
import '../helpers/dist_worker_scripts.dart';

const String _run = '20261231-120000-aaaa';

/// One failure as Gradle prints it.
String _wrong(String text) =>
    '* What went wrong:\n$text\n\n* Try:\n> Run with --stacktrace option.\n';

/// self-linux, 2026-12-30: ten minutes in, then all of it again elsewhere.
final String _handshake = _wrong('''
Execution failed for task ':app:produceReleaseComposeMapping' (registered by plugin 'com.android.internal.application').
> Could not resolve all files for configuration ':app:composeMappingProducerClasspath'.
   > Could not download asm-tree-9.9.1.jar (org.ow2.asm:asm-tree:9.9.1)
      > Could not get resource 'https://repo.maven.apache.org/maven2/org/ow2/asm/asm-tree/9.9.1/asm-tree-9.9.1.jar'.
         > Could not GET 'https://repo.maven.apache.org/maven2/org/ow2/asm/asm-tree/9.9.1/asm-tree-9.9.1.jar'.
            > The server may not support the client's requested TLS protocol versions: (TLSv1.2, TLSv1.3).
               > Remote host terminated the handshake''');

// The next ones as Gradle 8.14 printed them against a server made to fail so.
final String _halfABody = _wrong(
  '''
Execution failed for task ':t'.
> Could not resolve all files for configuration ':x'.
   > Could not download a-1.jar (g:a:1)
      > Could not get resource 'http://127.0.0.1/g/a/1/a-1.jar'.
         > Premature end of Content-Length delimited message body (expected: 5,000; received: 4)''',
);

String _status(int code) => _wrong(
  '''
Execution failed for task ':t'.
> Could not resolve all files for configuration ':x'.
   > Could not resolve g:a:1.
      > Could not get resource 'http://127.0.0.1/g/a/1/a-1.pom'.
         > Could not HEAD 'http://127.0.0.1/g/a/1/a-1.pom'. Received status code $code from server: X''',
);

final String _notThere = _wrong('''
Execution failed for task ':t'.
> Could not resolve all files for configuration ':x'.
   > Could not find g:a:1.
     Searched in the following locations:
       - http://127.0.0.1/g/a/1/a-1.pom''');

final String _compile = _wrong('''
Execution failed for task ':app:compileReleaseJavaWithJavac'.
> Compilation failed; see the compiler error output for details.''');

void main() {
  late DistWorkerCheckout co;
  late Directory bin;

  void program(String path, String body) {
    File(path)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('#!/usr/bin/env bash\n$body');
    Process.runSync('chmod', <String>['+x', path]);
  }

  setUp(() {
    co = DistWorkerCheckout.create(<String>['worker_build.sh']);
    bin = Directory('${co.home.path}/bin')..createSync();
    // What the script asks of the machine before it builds.
    for (final String name in <String>['flutter', 'cargo', 'keytool']) {
      program('${bin.path}/$name', 'exit 0\n');
    }
    Directory('${co.home.path}/sdk/platforms').createSync(recursive: true);
    Directory('${co.home.path}/sdk/ndk/1.2.3').createSync(recursive: true);
    File('${co.checkout}/fushi/android/app/build.gradle')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('ndkVersion "1.2.3"\n');
    // No Rust library to build.
    File('${co.checkout}/tool/native_crates.py')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('');
    Directory('${co.state}/lock').createSync(recursive: true);
    File('${co.state}/lock/owner').writeAsStringSync('$_run\n');
  });
  tearDown(() => co.home.deleteSync(recursive: true));

  /// Builds with a Gradle whose n-th start prints and fails with [failures]'
  /// n-th text and is green after the last; how often it started, too.
  Future<({int code, String log, int starts})> build(
    List<String> failures, {
    List<String> command = const <String>['gradle', ':app:assembleDebug'],
  }) async {
    final Directory says = Directory('${co.home.path}/says')
      ..createSync(recursive: true);
    for (int i = 0; i < failures.length; i++) {
      File('${says.path}/${i + 1}').writeAsStringSync(failures[i]);
    }
    final File starts = File('${co.home.path}/starts')..writeAsStringSync('');
    final String gradle =
        '[ "\$1" = --stop ] && exit 0\n'
        'echo "\$PWD \$*" >> "${starts.path}"\n'
        'n=\$(wc -l < "${starts.path}"); f="${says.path}/\$((n))"\n'
        '[ -f "\$f" ] || { echo "BUILD SUCCESSFUL"; exit 0; }\n'
        'cat "\$f" >&2; echo "BUILD FAILED"; exit 1\n';
    program('${co.checkout}/fushi/android/gradlew', gradle);
    program(
      '${bin.path}/flutter',
      'case "\$*" in *--config-only*) exit 0 ;; esac\n$gradle',
    );
    final ProcessResult r = await Process.run(
      co.bash,
      <String>['${co.tool}/worker_build.sh', ...command],
      environment: workerScriptEnv(<String, String>{
        'PATH': '${bin.path}:${Platform.environment['PATH']}',
        'ANDROID_HOME': '${co.home.path}/sdk',
        'JAVA_HOME': '',
        'DIST_TENURE': _run,
      }),
    );
    return (
      code: r.exitCode,
      log: '${r.stdout}',
      starts: starts.readAsLinesSync().length,
    );
  }

  test(
    'a download that broke off: the build goes on here and is green',
    () async {
      for (final String cut in <String>[
        _handshake,
        _halfABody,
        _status(503),
        _status(429),
        '$_handshake$_halfABody',
      ]) {
        final ({int code, String log, int starts}) r = await build(<String>[
          cut,
        ]);
        expect(r.starts, 2, reason: '$cut\n${r.log}');
        expect(r.code, 0, reason: r.log);
        expect(r.log, contains('resuming it here (1 of 2)'));
        expect(r.log, contains('BUILD SUCCESSFUL'));
      }
    },
  );

  test('flutter build apk goes on the same way', () async {
    final ({int code, String log, int starts}) r = await build(
      <String>[_handshake],
      command: <String>['flutter', 'apk', '--debug'],
    );
    expect(r.starts, 2, reason: r.log);
    expect(r.code, 0);
  });

  test('any other failure is red at once', () async {
    for (final String red in <String>[
      _compile,
      _notThere,
      _status(403),
      '$_handshake$_compile',
      '$_compile$_handshake',
      '$_handshake$_notThere',
      // Words of a download outside what Gradle says went wrong.
      "> Could not get resource 'http://127.0.0.1/a.jar'.\n$_compile",
      'no reason given\n',
    ]) {
      final ({int code, String log, int starts}) r = await build(<String>[red]);
      expect(r.starts, 1, reason: '$red\n${r.log}');
      expect(r.code, 1, reason: r.log);
      expect(r.log, isNot(contains('resuming')));
    }
  });

  test(
    'the code is wrong once the download is through: red, not run again',
    () async {
      final ({int code, String log, int starts}) r = await build(<String>[
        _handshake,
        _compile,
      ]);
      expect(r.starts, 2);
      expect(r.code, 1);
      expect(r.log, contains('Compilation failed'));
    },
  );

  test('a network that stays away: red after two resumes', () async {
    final ({int code, String log, int starts}) r = await build(
      List<String>.filled(9, _handshake),
    );
    expect(r.starts, 3);
    expect(r.code, 1);
    expect(r.log, contains('broke off again after 2 resumes'));
  });
}
