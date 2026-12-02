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

import '../../tool/sched/sched_remote_ssh.dart'
    show
        kSchedTrustedCheckouts,
        schedTrustedInstallScript,
        schedTrustedPinCommand;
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
      for (final ({String source, String installed}) e in parseWorkerFiles(
        File('$_dist/$kWorkerFilesManifest').readAsStringSync(),
      )) {
        File('$_dist/${e.source}').copySync('$dir/${e.source}');
      }
      File(
        '$dir/worker_slot.sh',
      ).writeAsStringSync(slotExtra, mode: FileMode.append);
      // Each git command is a literal at its call: git_entry_env_test reads
      // what git is given (the keys `config` writes) where it is called, and
      // a list held in a loop variable is invisible to it.
      void gitInRepo(List<String> args) {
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

      gitInRepo(<String>['init', '-q', '-b', kWorkerScriptsBranch]);
      gitInRepo(<String>['config', 'uploadpack.allowFilter', 'true']);
      gitInRepo(<String>['config', 'uploadpack.allowAnySHA1InWant', 'true']);
      gitInRepo(<String>['add', '-A']);
      gitInRepo(<String>['commit', '-q', '-m', 'x']);
      return dir;
    }

    final String dir = publish('official', '# develop\n');
    publish('evil', '# EVIL\n');
    final String bash = _bash();
    final String fakeGit = _slash('${tmp.path}/fakebin/git');
    Future<SchedWorkerFiles> fetchFiles(Map<String, String> extra) =>
        schedFetchOfficialScripts(
          tempParent: Directory('${tmp.path}/state'),
          environment: <String, String>{...Platform.environment, ...extra},
          gitCommand: <String>[bash, fakeGit],
        );
    void pointOfficialAt(String to) => GitHttpsServer.writeFakeGit(
      fakeGit,
      bash: bash,
      from: kWorkerScriptsUrl,
      to: to,
    );
    pointOfficialAt(server.urlOf('official'));
    Future<String> fetch(Map<String, String> extra) async =>
        (await fetchFiles(extra)).version;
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
    // The files themselves come along, by their installed names: what a
    // trusted worker is given.
    final SchedWorkerFiles files = await fetchFiles(const <String, String>{});
    expect(files.version, official);
    for (final ({String source, String installed}) e in parseWorkerFiles(
      manifest,
    )) {
      expect(
        files.files[e.installed],
        File('$dir/${e.source}').readAsBytesSync(),
        reason: e.installed,
      );
    }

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

  test('git sees the same environment on both sides: the shim\'s '
      'GIT_ENV_KEEP / GIT_ENV_PROXY are the scheduler\'s lists', () {
    final String shim = File('$_dist/worker_shim.sh').readAsStringSync();
    List<String> words(String name) => RegExp(
      "^$name='([^']*)'",
      multiLine: true,
    ).firstMatch(shim)!.group(1)!.split(' ');
    expect(words('GIT_ENV_KEEP'), kWorkerGitEnvKeep);
    expect(words('GIT_ENV_PROXY'), kWorkerGitEnvProxy);
    expect(
      workerGitEnvironment(const <String, String>{
        'PATH': '/bin',
        'https_proxy': 'http://p:1',
        'No_Proxy': 'localhost',
        'GIT_DIR': '/evil',
        'HOME': '/home/x',
        'ANDROID_HOME': '/sdk',
      }),
      <String, String>{
        'PATH': '/bin',
        'https_proxy': 'http://p:1',
        'No_Proxy': 'localhost',
      },
    );
  });

  test('a set of worker files is kept across restarts, and one that does '
      'not add up to its version is not', () {
    final String manifest = File(
      '$_dist/$kWorkerFilesManifest',
    ).readAsStringSync();
    final List<({String source, String installed})> entries = parseWorkerFiles(
      manifest,
    );
    final SchedWorkerFiles files = SchedWorkerFiles(
      version: workerScriptsVersion(manifest, _read),
      files: <String, List<int>>{
        for (final ({String source, String installed}) e in entries)
          e.installed: _read(e.source),
      },
    );
    final Directory kept = Directory('${tmp.path}/kept');
    expect(SchedWorkerFiles.load(kept), isNull);
    files.save(kept);
    final SchedWorkerFiles? back = SchedWorkerFiles.load(kept);
    expect(back?.version, files.version);
    expect(back?.files.keys.toSet(), files.files.keys.toSet());
    File(
      '${kept.path}/${files.version}/worker_run.sh',
    ).writeAsStringSync('# changed\n', mode: FileMode.append);
    expect(SchedWorkerFiles.load(kept), isNull);
  });

  test('a trusted worker gets the files byte for byte under its version, '
      'checked whenever it is installed; the installed prepare says what the '
      'machine lacks', () async {
    final String manifest = File(
      '$_dist/$kWorkerFilesManifest',
    ).readAsStringSync();
    final List<({String source, String installed})> entries = parseWorkerFiles(
      manifest,
    );
    final SchedWorkerFiles files = SchedWorkerFiles(
      version: workerScriptsVersion(manifest, _read),
      files: <String, List<int>>{
        for (final ({String source, String installed}) e in entries)
          e.installed: _read(e.source),
      },
    );
    final String home = _slash('${tmp.path}/home');
    Directory(home).createSync();
    File(
      '${tmp.path}/install.sh',
    ).writeAsStringSync(schedTrustedInstallScript(files));
    ProcessResult run() => Process.runSync(_bash(), <String>[
      '-c',
      'HOME="\$1" bash "\$2"',
      'x',
      home,
      _slash('${tmp.path}/install.sh'),
    ]);
    final ProcessResult r = run();
    expect(r.exitCode, 0, reason: '${r.stderr}');
    final String dir = '$home/.fushi-dist/scripts/${files.version}';
    for (final MapEntry<String, List<int>> f in files.files.entries) {
      expect(File('$dir/${f.key}').readAsBytesSync(), f.value, reason: f.key);
    }
    // An install that is there is checked, not taken for the files: one
    // that differs is replaced.
    File('$dir/worker_run.sh').writeAsStringSync('# mine\n');
    expect(run().exitCode, 0, reason: '${run().stderr}');
    expect(
      File('$dir/worker_run.sh').readAsBytesSync(),
      files.files['worker_run.sh'],
    );
    // Installs of one version at once leave one directory holding the
    // files, nothing moved inside it.
    Directory(dir).deleteSync(recursive: true);
    final List<ProcessResult> together = await Future.wait(
      <Future<ProcessResult>>[
        for (int i = 0; i < 4; i++)
          Process.run(_bash(), <String>[
            '-c',
            'HOME="\$1" bash "\$2"',
            'x',
            home,
            _slash('${tmp.path}/install.sh'),
          ]),
      ],
    );
    for (final ProcessResult t in together) {
      expect(t.exitCode, 0, reason: '${t.stderr}');
    }
    expect(
      Directory(dir)
          .listSync()
          .map((FileSystemEntity e) => _slash(e.path).split('/').last)
          .toSet(),
      files.files.keys.toSet(),
    );
    for (final MapEntry<String, List<int>> f in files.files.entries) {
      expect(File('$dir/${f.key}').readAsBytesSync(), f.value, reason: f.key);
    }
    expect(
      Directory(
        '$home/.fushi-dist/scripts',
      ).listSync().map((FileSystemEntity e) => _slash(e.path).split('/').last),
      <String>[files.version],
      reason: 'no temp directory left behind',
    );
    final ProcessResult missing = Process.runSync(_bash(), <String>[
      '$dir/worker_prepare.sh',
      '--missing',
    ]);
    expect(missing.exitCode, 0, reason: '${missing.stderr}');
    expect('${missing.stdout}'.trim(), anyOf('', 'python'));
  });

  // Review of #4821: an install kept the 5 newest versions and deleted the
  // rest, also one a slot (of this daemon or another on the machine) still
  // runs. A take pins its version in the checkout's lock; an install skips
  // every pinned version, and the pin goes with the lock.
  test('an install keeps every version a held slot pinned, whoever took '
      'it, and only while the lock is there', () {
    final String home = _slash('${tmp.path}/home');
    final String scripts = '$home/.fushi-dist/scripts';
    final List<String> old = <String>[for (int i = 1; i <= 7; i++) '$i' * 40];
    // Seven older versions, 1 the oldest; a checkout under a workdir of its
    // own (another daemon's naming) whose lock pins 1, one whose lock pins
    // 2 is gone again (its listing stays: harmless).
    final ProcessResult setup = Process.runSync(_bash(), <String>[
      '-c',
      r'set -e; H=$1; shift; i=1; for v in "$@"; do '
          r'mkdir -p "$H/.fushi-dist/scripts/$v"; '
          r'touch -t "2020010${i}0000" "$H/.fushi-dist/scripts/$v"; '
          r'i=$((i + 1)); done; '
          r'mkdir -p "$H/other/place/.git/fushi-dist/lock" "$H/gone"',
      'x',
      home,
      ...old,
    ]);
    expect(setup.exitCode, 0, reason: '${setup.stderr}');
    ProcessResult inCheckout(String dir, String command) =>
        Process.runSync(_bash(), <String>[
          '-c',
          r'cd "$2" && HOME="$1" bash -c "$3"',
          'x',
          home,
          dir,
          command,
        ]);
    final ProcessResult pin = inCheckout(
      '$home/other/place',
      schedTrustedPinCommand(old[0]),
    );
    expect(pin.exitCode, 0, reason: '${pin.stderr}');
    expect(
      File(
        '$home/other/place/.git/fushi-dist/lock/scripts',
      ).readAsStringSync().trim(),
      old[0],
    );
    expect(Directory('$home/$kSchedTrustedCheckouts').listSync(), hasLength(1));
    // A pin never turns a refused take into a granted one, and never fails
    // a granted take itself (no lock directory to write into).
    expect(
      inCheckout(home, 'exit 75 && ${schedTrustedPinCommand(old[1])}').exitCode,
      75,
    );
    expect(
      inCheckout(
        '$home/gone',
        'true && ${schedTrustedPinCommand(old[1])}',
      ).exitCode,
      0,
    );

    final SchedWorkerFiles files = SchedWorkerFiles(
      version: 'f' * 40,
      files: <String, List<int>>{'worker_run.sh': utf8.encode('echo run\n')},
    );
    File(
      '${tmp.path}/install.sh',
    ).writeAsStringSync(schedTrustedInstallScript(files));
    Set<String> install() {
      final ProcessResult r = Process.runSync(_bash(), <String>[
        '-c',
        'HOME="\$1" bash "\$2"',
        'x',
        home,
        _slash('${tmp.path}/install.sh'),
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      return <String>{
        for (final FileSystemEntity e in Directory(scripts).listSync())
          _slash(e.path).split('/').last,
      };
    }

    // The newest five (the new one and 7..4) and the pinned 1.
    expect(install(), <String>{
      files.version,
      old[6],
      old[5],
      old[4],
      old[3],
      old[0],
    });
    // The slot let go (drop / a stale lock taken over): 1 is old like any.
    Directory(
      '$home/other/place/.git/fushi-dist/lock',
    ).deleteSync(recursive: true);
    expect(install(), <String>{files.version, old[6], old[5], old[4], old[3]});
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
    // prepare.env lines the shim cannot read are said, not dropped quietly.
    expect(
      schedScriptsStatus(
        SchedWorkerScripts.fromHello(const <String, String>{
          'scripts_version': a,
          'prepare_env_ignored': 'line 2',
        }),
        official: a,
        officialWhy: null,
      ),
      contains('prepare.env ignores line 2 (not KEY=value)'),
    );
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
