// sched_worker_scripts.dart: the scheduler's view of a shim worker's
// installed files must agree with the shim's own (worker_shim.sh
// scripts_version_of / manifest_entries), and develop's version is read
// from the one fixed source a worker updates from.

// Every test drives bash, git and a local https server; a step is a few
// seconds on Windows with suites running side by side.
@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_worker_scripts.dart';
import '../helpers/git_https_server.dart';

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
    expect(
      parseWorkerFiles('# c\n\n  # indented\nworker_a.sh a.sh\r\n'),
      <Object>[(source: 'worker_a.sh', installed: 'a.sh')],
    );
  });

  /// Runs the shim's hello with [manifest] as the installed list.
  Future<String> shimVersion(String manifest) async {
    final String home = _slash('${tmp.path}/home');
    Directory(home).createSync(recursive: true);
    for (final ({String source, String installed}) e in parseWorkerFiles(
      File('$_dist/$kWorkerFilesManifest').readAsStringSync(),
    )) {
      File('$_dist/${e.source}').copySync('$home/${e.installed}');
    }
    File('$home/files.txt').writeAsStringSync(manifest);
    final ProcessResult r = await Process.run(
      _bash(),
      <String>['$home/shim'],
      environment: <String, String>{
        'FUSHI_WORKER_HOME': home,
        'SSH_ORIGINAL_COMMAND': 'hello',
      },
    );
    expect(r.exitCode, 0, reason: '${r.stderr}');
    return RegExp(
      r'^scripts_version=(.*)$',
      multiLine: true,
    ).firstMatch('${r.stdout}')!.group(1)!.trim();
  }

  test('one rule on both sides: the shim and the scheduler read every list '
      'the same way', () async {
    String version(String manifest) {
      try {
        return workerScriptsVersion(manifest, (String s) {
          // The shim reads the installed copies; these are the same files.
          final String name = parseWorkerFiles(manifest)
              .firstWhere(
                (({String source, String installed}) e) => e.source == s,
              )
              .installed;
          return File('${tmp.path}/home/$name').readAsBytesSync();
        });
      } on FormatException {
        return 'invalid';
      }
    }

    const String body =
        'worker_shim.sh shim\nworker_slot.sh slot.sh\n'
        'worker_files.txt files.txt\n';
    for (final String manifest in <String>[
      body,
      '# head\n$body',
      '   # indented comment\n$body',
      '\t#tab comment\n$body',
      '\n   \n$body',
      body.replaceAll('\n', '\r\n'),
      body.replaceAll(' ', ' \t '),
      '  ${body.replaceAll('\n', '  \n')}',
      'worker_shim.sh shim\nworker_slot.sh slot.sh',
      '$body worker_x.sh\n',
      '${body}worker_x.sh x.sh y\n',
      '${body}worker_x.sh limits\n',
      '$body#worker_x.sh x.sh\n',
      '${body}worker_x.sh ../x.sh\n',
    ]) {
      final String shim = await shimVersion(manifest);
      expect(shim, version(manifest), reason: jsonEncode(manifest));
    }
    // One hello per list; a shim start is a few seconds on Windows.
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('the version is the one the shim reports for the same files', () async {
    final String manifest = File(
      '$_dist/$kWorkerFilesManifest',
    ).readAsStringSync();
    expect(await shimVersion(manifest), workerScriptsVersion(manifest, _read));
  });

  test('develop\'s version is read over https from the fixed official URL; '
      'GIT_* variables and config files cannot point it elsewhere', () async {
    final GitHttpsServer server = await GitHttpsServer.start(
      _slash('${tmp.path}/srv'),
      bash: _bash(),
    );
    addTearDown(server.close);
    String publish(String name, String slotExtra) {
      final String repo = '${server.root}/$name';
      final String dir = '$repo/$kWorkerScriptsDir';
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
      ).writeAsStringSync(slotExtra, mode: FileMode.append);
      for (final List<String> args in <List<String>>[
        <String>['init', '-q', '-b', kWorkerScriptsBranch],
        <String>['config', 'uploadpack.allowFilter', 'true'],
        <String>['config', 'uploadpack.allowAnySHA1InWant', 'true'],
        <String>['add', '-A'],
        <String>['commit', '-q', '-m', 'x'],
      ]) {
        final ProcessResult r = Process.runSync('git', <String>[
          '-c',
          'core.autocrlf=false',
          '-c',
          'user.name=t',
          '-c',
          'user.email=t@example.invalid',
          ...args,
        ], workingDirectory: repo);
        expect(r.exitCode, 0, reason: '${r.stderr}');
      }
      return dir;
    }

    final String dir = publish('official', '# develop\n');
    publish('evil', '# EVIL\n');
    final String bash = _bash();
    final String fakeGit = _slash('${tmp.path}/fakebin/git');
    void pointOfficialAt(String to) => GitHttpsServer.writeFakeGit(
      fakeGit,
      bash: bash,
      from: kWorkerScriptsUrl,
      to: to,
    );
    pointOfficialAt(server.urlOf('official'));
    Future<String> fetch(Map<String, String> extra) =>
        schedFetchOfficialScriptsVersion(
          tempParent: Directory('${tmp.path}/state'),
          environment: <String, String>{...Platform.environment, ...extra},
          gitCommand: <String>[bash, fakeGit],
        );
    final String manifest = File(
      '$dir/$kWorkerFilesManifest',
    ).readAsStringSync();
    final String official = workerScriptsVersion(
      manifest,
      (String s) => File('$dir/$s').readAsBytesSync(),
    );
    final String got = await fetch(<String, String>{
      'GIT_CONFIG_COUNT': '1',
      'GIT_CONFIG_KEY_0': 'url.${server.urlOf('evil')}.insteadOf',
      'GIT_CONFIG_VALUE_0': server.urlOf('official'),
      'GIT_DIR': '${server.root}/evil/.git',
    });
    expect(got, official);
    expect(got, isNot(workerScriptsVersion(manifest, _read)));
    // Nothing of the fetch is kept.
    expect(Directory('${tmp.path}/state').listSync(), isEmpty);

    // No config file is read: the account's allowing file:// and
    // rewriting the URL to the evil copy changes nothing.
    final String evilFile = Uri.directory('${server.root}/evil').toString();
    File('${server.home}/.gitconfig').writeAsStringSync(
      '[protocol "file"]\n\tallow = always\n'
      '[protocol]\n\tallow = always\n'
      '[url "$evilFile"]\n'
      '\tinsteadOf = ${server.urlOf('official')}\n'
      '\tinsteadOf = $kWorkerScriptsUrl\n',
    );
    expect(
      await fetch(<String, String>{
        'HOME': server.home,
        'USERPROFILE': server.home,
      }),
      official,
    );

    // Not https: refused, whatever the URL is rewritten to.
    pointOfficialAt(evilFile);
    await expectLater(
      fetch(const <String, String>{}),
      throwsA(
        isA<StateError>().having(
          (StateError e) => e.message,
          'message',
          contains("transport 'file' not allowed"),
        ),
      ),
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
