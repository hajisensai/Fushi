// sched_worker_scripts.dart: the scheduler's view of a shim worker's
// installed files must agree with the shim's own (worker_shim.sh
// scripts_version_of / manifest_entries), and develop's version is read
// from the one fixed source a worker updates from.

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_worker_scripts.dart';

const String _dist = 'tool/dist_test';

String _bash() {
  if (!Platform.isWindows) return 'bash';
  final String exec =
      '${Process.runSync('git', <String>['--exec-path']).stdout}'.trim();
  return '${File(exec).parent.parent.parent.path}/bin/bash.exe';
}

String _slash(String p) => p.replaceAll(r'\', '/');

List<int> _read(String source) => File('$_dist/$source').readAsBytesSync();

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('worker_scripts_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('worker_files.txt lists the shim and itself, and every file exists', () {
    final String manifest = File(
      '$_dist/$kWorkerFilesManifest',
    ).readAsStringSync();
    final List<({String source, String installed})> entries = parseWorkerFiles(
      manifest,
    );
    expect(entries, contains((source: 'worker_shim.sh', installed: 'shim')));
    expect(
      entries,
      contains((source: kWorkerFilesManifest, installed: 'files.txt')),
    );
    for (final ({String source, String installed}) e in entries) {
      expect(File('$_dist/${e.source}').existsSync(), isTrue, reason: e.source);
    }
  });

  test('the list takes worker files only (as the shim checks it)', () {
    for (final String bad in <String>[
      'worker_slot.sh limits',
      'worker_slot.sh prepare.env',
      'worker_slot.sh ../slot.sh',
      '../worker_slot.sh slot.sh',
      'other.sh slot.sh',
      'worker_slot.sh slot.sh extra',
      'worker_slot.sh',
    ]) {
      expect(
        () => parseWorkerFiles('$bad\n'),
        throwsFormatException,
        reason: bad,
      );
    }
    expect(parseWorkerFiles('# c\n\nworker_a.sh a.sh\r\n'), <Object>[
      (source: 'worker_a.sh', installed: 'a.sh'),
    ]);
  });

  test('the version is the one the shim reports for the same files', () {
    final String home = _slash('${tmp.path}/home');
    Directory(home).createSync();
    final String manifest = File(
      '$_dist/$kWorkerFilesManifest',
    ).readAsStringSync();
    for (final ({String source, String installed}) e in parseWorkerFiles(
      manifest,
    )) {
      File('$_dist/${e.source}').copySync('$home/${e.installed}');
    }
    final ProcessResult r = Process.runSync(
      _bash(),
      <String>['$home/shim'],
      environment: <String, String>{
        'FUSHI_WORKER_HOME': home,
        'SSH_ORIGINAL_COMMAND': 'hello',
      },
    );
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect(
      '${r.stdout}',
      contains('scripts_version=${workerScriptsVersion(manifest, _read)}\n'),
    );
  });

  test('develop\'s version is read from the fixed official URL', () async {
    final String official = _slash('${tmp.path}/official');
    final String dir = '$official/$kWorkerScriptsDir';
    Directory(dir).createSync(recursive: true);
    for (final String f in <String>[
      'worker_shim.sh',
      'worker_slot.sh',
      kWorkerFilesManifest,
    ]) {
      File('$_dist/$f').copySync('$dir/$f');
    }
    File(
      '$dir/worker_slot.sh',
    ).writeAsStringSync('# develop\n', mode: FileMode.append);
    void git(List<String> args) {
      final ProcessResult r = Process.runSync('git', <String>[
        '-c',
        'core.autocrlf=false',
        '-c',
        'user.name=t',
        '-c',
        'user.email=t@example.invalid',
        ...args,
      ], workingDirectory: official);
      expect(r.exitCode, 0, reason: '${r.stderr}');
    }

    git(<String>['init', '-q', '-b', kWorkerScriptsBranch]);
    git(<String>['config', 'uploadpack.allowFilter', 'true']);
    git(<String>['config', 'uploadpack.allowAnySHA1InWant', 'true']);
    git(<String>['add', '-A']);
    git(<String>['commit', '-q', '-m', 'x']);

    Map<String, String> redirect(String to) => <String, String>{
      ...Platform.environment,
      'GIT_CONFIG_COUNT': '1',
      'GIT_CONFIG_KEY_0': 'url.$to.insteadOf',
      'GIT_CONFIG_VALUE_0': kWorkerScriptsUrl,
    };
    final String got = await schedFetchOfficialScriptsVersion(
      tempParent: Directory('${tmp.path}/state'),
      environment: redirect('${Uri.directory(official)}'),
    );
    final String manifest = File(
      '$dir/$kWorkerFilesManifest',
    ).readAsStringSync();
    expect(
      got,
      workerScriptsVersion(
        manifest,
        (String s) => File('$dir/$s').readAsBytesSync(),
      ),
    );
    expect(got, isNot(workerScriptsVersion(manifest, _read)));
    // Nothing of the fetch is kept.
    expect(Directory('${tmp.path}/state').listSync(), isEmpty);

    await expectLater(
      schedFetchOfficialScriptsVersion(
        tempParent: Directory('${tmp.path}/state'),
        environment: redirect('${Uri.directory('${tmp.path}/nothing-here')}'),
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('status: version, behind or current, and what the owner has to do', () {
    const String a = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const String b = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    final SchedWorkerScripts hello =
        SchedWorkerScripts.fromHello(const <String, String>{
          'scripts_version': a,
          'scripts_from': 'setup 123',
          'auto_update': 'no',
          'update_error': '2026-12-02T00:00:00Z fetching failed',
        });
    expect(hello.version, a);
    expect(hello.autoUpdate, isFalse);
    expect(schedScriptsWantUpdate(hello, b), isFalse);
    expect(
      schedScriptsStatus(hello, official: b, officialWhy: null),
      allOf(
        contains('behind develop bbbbbbbbbb'),
        contains('rerun worker_setup --auto-update'),
        contains('last update failed: 2026-12-02T00:00:00Z fetching failed'),
      ),
    );
    const SchedWorkerScripts on = SchedWorkerScripts(
      version: a,
      autoUpdate: true,
    );
    expect(schedScriptsWantUpdate(on, b), isTrue);
    expect(schedScriptsWantUpdate(on, a), isFalse);
    expect(schedScriptsWantUpdate(on, null), isFalse);
    expect(
      schedScriptsStatus(on, official: a, officialWhy: null),
      'scripts aaaaaaaaaa current, auto-update on',
    );
    expect(
      schedScriptsStatus(on, official: null, officialWhy: 'offline'),
      contains('develop\'s version unknown (offline)'),
    );
    final SchedWorkerScripts older = SchedWorkerScripts.fromHello(
      const <String, String>{'flutter': '3.50.0'},
    );
    expect(older.version, isNull);
    expect(schedScriptsWantUpdate(older, b), isFalse);
    expect(
      schedScriptsStatus(older, official: b, officialWhy: null),
      contains('predate auto-update'),
    );
    expect(schedScriptsStatus(null, official: b, officialWhy: null), '');
    // What `git hash-object` gives.
    expect(
      gitBlobId(const <int>[]),
      'e69de29bb2d1d6434b8b29ae775ad8c2e48c5391',
    );
    expect(
      gitBlobId(utf8.encode('hi\n')),
      '45b983be36b73c0788dc9cbcb76cbb80fc7bb057',
    );
  });
}
