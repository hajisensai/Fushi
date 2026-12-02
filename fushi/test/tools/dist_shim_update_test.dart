// Contract of worker_shim.sh `update` and of worker_setup.sh's install
// (docs/specs/2026-10-24-distributed-unit-tests.md §7.2 "自动更新"): the
// worker's installed files are replaced only with the owner's consent
// (AUTO_UPDATE=1), only from the official repository's develop branch over
// https (the URL is a constant in the shim; these tests point that very URL
// at a local HTTPS git server through the account's own ~/.gitconfig, the
// one way an owner could), never from anything the request names, pushed or
// put into the environment, never in the middle of a run, only after the new
// scripts parse, and never touching the owner's own files.

// Every test drives bash, git and a local https server; a step is a few
// seconds on Windows with suites running side by side.
@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/git_https_server.dart';

const String _officialUrl = 'https://github.com/hajisensai/Fushi';
const String _dist = 'tool/dist_test';

/// Git Bash on Windows (never the WSL `bash.exe` System32 may put first),
/// `bash` elsewhere.
String _bash() {
  if (!Platform.isWindows) return 'bash';
  final String exec =
      '${Process.runSync('git', <String>['--exec-path']).stdout}'.trim();
  final String root = File(exec).parent.parent.parent.path;
  return '$root/bin/bash.exe';
}

String _slash(String p) => p.replaceAll(r'\', '/');

ProcessResult _git(String dir, List<String> args) {
  final ProcessResult r = Process.runSync('git', <String>[
    '-c',
    'core.autocrlf=false',
    '-c',
    'user.name=t',
    '-c',
    'user.email=t@example.invalid',
    ...args,
  ], workingDirectory: dir);
  if (r.exitCode != 0) {
    fail('git ${args.join(' ')}: ${r.stderr}');
  }
  return r;
}

String _slot() => File('$_dist/worker_slot.sh').readAsStringSync();

void main() {
  late Directory root;
  late String home;
  late GitHttpsServer server;
  late String bash;

  /// Repository [name] on the server gets a develop commit with [files]
  /// (name under fushi/tool/dist_test -> content; null = this checkout's
  /// copy) on top of the real worker files; returns the commit.
  String publish(Map<String, String?> files, {String name = 'official'}) {
    final String repo = '${server.root}/$name';
    if (!Directory(repo).existsSync()) {
      Directory(repo).createSync(recursive: true);
      _git(repo, <String>['init', '-q', '-b', 'develop']);
      // What a partial, shallow clone of it needs.
      _git(repo, <String>['config', 'uploadpack.allowFilter', 'true']);
      _git(repo, <String>['config', 'uploadpack.allowAnySHA1InWant', 'true']);
    }
    final String dir = '$repo/fushi/$_dist';
    Directory(dir).createSync(recursive: true);
    for (final String f in <String>[
      'worker_shim.sh',
      'worker_slot.sh',
      'worker_files.txt',
    ]) {
      if (!File('$dir/$f').existsSync()) {
        File('$_dist/$f').copySync('$dir/$f');
      }
    }
    for (final MapEntry<String, String?> e in files.entries) {
      File('$dir/${e.key}').writeAsStringSync(
        e.value ?? File('$_dist/${e.key}').readAsStringSync(),
      );
    }
    _git(repo, <String>['add', '-A']);
    _git(repo, <String>['commit', '-q', '--allow-empty', '-m', 'x']);
    return '${_git(repo, <String>['rev-parse', 'HEAD']).stdout}'.trim();
  }

  /// Installs this checkout's worker files the way worker_setup.sh does.
  void installCurrent() {
    for (final (String src, String dest) in <(String, String)>[
      ('worker_shim.sh', 'shim'),
      ('worker_slot.sh', 'slot.sh'),
      ('worker_files.txt', 'files.txt'),
    ]) {
      File('$_dist/$src').copySync('$home/$dest');
    }
  }

  setUp(() async {
    bash = _bash();
    root = Directory.systemTemp.createTempSync('dist_update_');
    home = _slash('${root.path}/worker');
    Directory(home).createSync();
    server = await GitHttpsServer.start(_slash(root.path), bash: bash);
    server.redirect(_officialUrl, 'official');
    publish(const <String, String?>{});
    installCurrent();
  });

  tearDown(() async {
    await server.close();
    root.deleteSync(recursive: true);
  });

  /// Runs the installed shim ([request] null: by its owner, with [args]);
  /// asynchronously, so the server in this isolate can answer.
  Future<ProcessResult> shim(
    String? request, {
    List<String> args = const <String>[],
    Map<String, String> extra = const <String, String>{},
  }) => Process.run(
    bash,
    <String>['$home/shim', ...args],
    environment: <String, String>{
      for (final MapEntry<String, String> e in Platform.environment.entries)
        if (e.key != 'SSH_ORIGINAL_COMMAND' && !e.key.startsWith('GIT_'))
          e.key: e.value,
      'HOME': server.home,
      'FUSHI_WORKER_HOME': home,
      'SSH_ORIGINAL_COMMAND': ?request,
      ...extra,
    },
    includeParentEnvironment: false,
  );

  Future<Map<String, String>> hello() async {
    final ProcessResult r = await shim('hello');
    expect(r.exitCode, 0, reason: '${r.stderr}');
    return <String, String>{
      for (final String l in '${r.stdout}'.split('\n'))
        if (l.contains('='))
          l.substring(0, l.indexOf('=')): l
              .substring(l.indexOf('=') + 1)
              .trim(),
    };
  }

  /// The owner's files, byte for byte.
  Map<String, String> ownerFiles() => <String, String>{
    for (final String f in <String>['limits', 'path', 'prepare.env'])
      f: File('$home/$f').readAsStringSync(),
  };

  void writeOwnerFiles({required bool autoUpdate}) {
    File('$home/limits').writeAsStringSync(
      '# mine\nMIN_FREE_DISK_GB=0\nMAX_SLOTS=2\n'
      '${autoUpdate ? 'AUTO_UPDATE=1\n' : ''}',
    );
    File('$home/path').writeAsStringSync('/opt/mine/bin\n');
    File('$home/prepare.env').writeAsStringSync('MY_SETTING=1\n');
  }

  String installed(String name) => File('$home/$name').readAsStringSync();

  test(
    'without the owner\'s AUTO_UPDATE=1 nothing is fetched or replaced',
    () async {
      writeOwnerFiles(autoUpdate: false);
      publish(<String, String?>{'worker_slot.sh': '${_slot()}# v2\n'});
      final Map<String, String> before = await hello();
      expect(before['auto_update'], 'no');
      expect(before['scripts_version'], matches(RegExp(r'^[0-9a-f]{40}$')));

      final ProcessResult r = await shim('update');
      expect(r.exitCode, 2, reason: '${r.stderr}');
      expect('${r.stderr}', contains('auto-update is off'));
      expect(installed('slot.sh'), isNot(contains('# v2')));
      expect(Directory('$home/update').existsSync(), isFalse);
      expect((await hello())['scripts_version'], before['scripts_version']);
    },
  );

  test('with it, the official develop\'s worker files are installed; the '
      'owner\'s files stay as they were', () async {
    writeOwnerFiles(autoUpdate: true);
    final Map<String, String> owner = ownerFiles();
    final String old = (await hello())['scripts_version']!;
    final String commit = publish(<String, String?>{
      'worker_slot.sh': '${_slot()}# v2\n',
    });

    final ProcessResult r = await shim('update');
    expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
    expect('${r.stdout}', contains('updated'));
    expect(installed('slot.sh'), endsWith('# v2\n'));
    final Map<String, String> h = await hello();
    expect(h['scripts_version'], isNot(old));
    expect(h['scripts_from'], commit);
    expect(h['auto_update'], 'yes');
    expect(h.containsKey('update_error'), isFalse);
    expect(ownerFiles(), owner);
    // Nothing of the fetch is left behind.
    expect(
      Directory(
        '$home/update',
      ).listSync().map((FileSystemEntity e) => _slash(e.path).split('/').last),
      unorderedEquals(<String>['checked', 'from']),
    );
  });

  test(
    'the request cannot name a source, and a pushed snapshot is not one',
    () async {
      writeOwnerFiles(autoUpdate: true);
      final String elsewhere = _slash('${root.path}/elsewhere');
      for (final String request in <String>[
        'update $elsewhere',
        'update file:///$elsewhere',
        'update https://example.com/x.git',
        'update develop',
        'update main',
        'update --branch=main',
        'update 0123456789abcdef0123456789abcdef01234567',
      ]) {
        final ProcessResult r = await shim(request);
        expect(r.exitCode, 2, reason: '$request\n${r.stderr}');
      }
      expect(Directory('$home/update').existsSync(), isFalse);

      // A requester's checkout (git-receive-pack writes these) with its own
      // worker scripts: never what `update` installs.
      final Directory work = Directory('$home/work/fushi/$_dist')
        ..createSync(recursive: true);
      File('$_dist/worker_files.txt').copySync('${work.path}/worker_files.txt');
      File('${work.path}/worker_shim.sh').writeAsStringSync('echo pwned\n');
      File('${work.path}/worker_slot.sh').writeAsStringSync('echo pwned\n');
      final String commit = publish(<String, String?>{
        'worker_slot.sh': '${_slot()}# v3\n',
      });
      expect((await shim('update')).exitCode, 0);
      expect(installed('shim'), isNot(contains('pwned')));
      expect(installed('slot.sh'), endsWith('# v3\n'));
      expect((await hello())['scripts_from'], commit);
    },
  );

  test('the environment cannot pick the source either: GIT_DIR, '
      'GIT_CONFIG_*, GIT_OBJECT_DIRECTORY, GIT_ALTERNATE_OBJECT_DIRECTORIES '
      'are dropped', () async {
    writeOwnerFiles(autoUpdate: true);
    final String evil = publish(<String, String?>{
      'worker_slot.sh': '${_slot()}# EVIL\n',
      'worker_shim.sh':
          '${File('$_dist/worker_shim.sh').readAsStringSync()}# EVIL\n',
    }, name: 'evil');
    expect(evil, isNotEmpty);
    // A bare copy whose objects and refs an environment could point at.
    final String evilBare = _slash('${root.path}/evil.git');
    _git(root.path, <String>[
      'clone',
      '-q',
      '--bare',
      '${server.root}/evil',
      evilBare,
    ]);
    final String commit = publish(<String, String?>{
      'worker_slot.sh': '${_slot()}# official\n',
    });
    final ProcessResult r = await shim(
      'update',
      extra: <String, String>{
        'GIT_DIR': evilBare,
        'GIT_OBJECT_DIRECTORY': '$evilBare/objects',
        'GIT_ALTERNATE_OBJECT_DIRECTORIES': '$evilBare/objects',
        'GIT_CONFIG_COUNT': '2',
        'GIT_CONFIG_KEY_0': 'url.${server.urlOf('evil')}.insteadOf',
        'GIT_CONFIG_VALUE_0': _officialUrl,
        'GIT_CONFIG_KEY_1': 'protocol.file.allow',
        'GIT_CONFIG_VALUE_1': 'always',
      },
    );
    expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
    expect(installed('slot.sh'), endsWith('# official\n'));
    expect(installed('slot.sh'), isNot(contains('EVIL')));
    expect(installed('shim'), isNot(contains('EVIL')));
    expect((await hello())['scripts_from'], commit);
  });

  test('only https is fetched, whatever the URL is rewritten to', () async {
    writeOwnerFiles(autoUpdate: true);
    final String local = _slash('${root.path}/local');
    Directory(local).createSync();
    _git(local, <String>['init', '-q', '-b', 'develop']);
    File('${server.home}/.gitconfig').writeAsStringSync(
      '[url "${Uri.directory(local)}"]\n\tinsteadOf = $_officialUrl\n',
    );
    final ProcessResult r = await shim(null, args: <String>['update']);
    expect(r.exitCode, 1, reason: '${r.stdout}${r.stderr}');
    expect((await hello())['update_error'], contains('fetching'));
  });

  test('not while a checkout is locked by a run, nor while paused; a run is '
      'turned down while an update works', () async {
    writeOwnerFiles(autoUpdate: true);
    publish(<String, String?>{'worker_slot.sh': '${_slot()}# v2\n'});
    final Directory lock = Directory('$home/work-2/.git/fushi-dist/lock')
      ..createSync(recursive: true);
    final ProcessResult held = await shim('update');
    expect(held.exitCode, 75, reason: '${held.stderr}');
    expect('${held.stderr}', contains('locked by a run'));
    expect(installed('slot.sh'), isNot(contains('# v2')));

    // A lock past the takeover age is nobody's.
    final ProcessResult age = await Process.run(bash, <String>[
      '-c',
      r'touch -t 202001010000 "$1"',
      'touch',
      _slash(lock.path),
    ]);
    expect(age.exitCode, 0);
    File('$home/pause').writeAsStringSync('');
    final ProcessResult paused = await shim('update');
    expect(paused.exitCode, 75, reason: '${paused.stderr}');
    expect('${paused.stderr}', contains('paused'));
    File('$home/pause').deleteSync();
    final ProcessResult ok = await shim('update');
    expect(ok.exitCode, 0, reason: '${ok.stdout}${ok.stderr}');
    expect(installed('slot.sh'), endsWith('# v2\n'));

    Directory('$home/update/lock').createSync(recursive: true);
    final ProcessResult run = await shim('lock 1 20261025-120000-aaaa');
    expect(run.exitCode, 75, reason: '${run.stderr}');
    expect('${run.stderr}', contains('updating'));
  });

  test('a new script that does not parse replaces nothing and is reported '
      'in hello; a good one later clears it', () async {
    writeOwnerFiles(autoUpdate: true);
    final String shimBefore = installed('shim');
    final String slotBefore = installed('slot.sh');
    final String version = (await hello())['scripts_version']!;
    publish(<String, String?>{
      'worker_slot.sh': '${_slot()}# v2\n',
      'worker_shim.sh':
          '${File('$_dist/worker_shim.sh').readAsStringSync()}\nif then fi (\n',
    });

    final ProcessResult r = await shim('update');
    expect(r.exitCode, 1, reason: '${r.stdout}${r.stderr}');
    expect('${r.stderr}', contains('does not parse'));
    expect(installed('shim'), shimBefore);
    expect(installed('slot.sh'), slotBefore);
    final Map<String, String> h = await hello();
    expect(h['scripts_version'], version);
    expect(h['update_error'], contains('worker_shim.sh'));

    // The request is throttled; the owner by hand is not.
    publish(<String, String?>{'worker_shim.sh': null});
    final ProcessResult again = await shim('update');
    expect(again.exitCode, 0);
    expect('${again.stdout}', contains('checked'));
    expect(installed('slot.sh'), slotBefore);

    final ProcessResult owner = await shim(null, args: <String>['update']);
    expect(owner.exitCode, 0, reason: '${owner.stderr}');
    expect(installed('slot.sh'), endsWith('# v2\n'));
    expect((await hello()).containsKey('update_error'), isFalse);
  });

  test('a list naming anything but worker files (an owner file, a path) '
      'installs nothing', () async {
    writeOwnerFiles(autoUpdate: true);
    final Map<String, String> owner = ownerFiles();
    for (final String bad in <String>[
      'worker_shim.sh shim\nworker_files.txt files.txt\nworker_slot.sh limits\n',
      'worker_shim.sh shim\nworker_files.txt files.txt\nworker_slot.sh ../x.sh\n',
      'worker_shim.sh shim\nworker_files.txt files.txt\n../../x.sh y.sh\n',
      'worker_slot.sh slot.sh\n',
    ]) {
      publish(<String, String?>{'worker_files.txt': bad});
      final ProcessResult r = await shim(null, args: <String>['update']);
      expect(r.exitCode, 1, reason: '$bad\n${r.stdout}${r.stderr}');
      expect(ownerFiles(), owner);
      expect(
        installed('files.txt'),
        File('$_dist/worker_files.txt').readAsStringSync(),
      );
    }
  });

  test('worker_setup.sh installs what worker_files.txt lists and sets '
      'AUTO_UPDATE only when asked', () async {
    final Directory fakeHome = Directory('${root.path}/setup-home')
      ..createSync();
    Future<ProcessResult> setup(List<String> args) => Process.run(
      bash,
      <String>[
        '$_dist/worker_setup.sh',
        'ssh-ed25519 AAAAtest c',
        '--no-seed',
        ...args,
      ],
      environment: <String, String>{'HOME': _slash(fakeHome.path)},
    );
    final String w = '${fakeHome.path}/.fushi-worker';
    expect((await setup(const <String>[])).exitCode, 0);
    expect(
      File('$w/shim').readAsStringSync(),
      File('$_dist/worker_shim.sh').readAsStringSync(),
    );
    expect(File('$w/slot.sh').readAsStringSync(), _slot());
    expect(
      File('$w/files.txt').readAsStringSync(),
      File('$_dist/worker_files.txt').readAsStringSync(),
    );
    expect(File('$w/limits').readAsStringSync(), contains('AUTO_UPDATE=0'));

    File('$w/limits').writeAsStringSync('MAX_SLOTS=3\nAUTO_UPDATE=0\n# mine\n');
    expect((await setup(const <String>['--auto-update'])).exitCode, 0);
    expect(
      File('$w/limits').readAsStringSync(),
      'MAX_SLOTS=3\n# mine\nAUTO_UPDATE=1\n',
    );
    expect((await setup(const <String>[])).exitCode, 0);
    expect(File('$w/limits').readAsStringSync(), contains('AUTO_UPDATE=1'));
    expect((await setup(const <String>['--no-auto-update'])).exitCode, 0);
    expect(
      File('$w/limits').readAsStringSync(),
      'MAX_SLOTS=3\n# mine\nAUTO_UPDATE=0\n',
    );
    expect((await setup(const <String>['--bogus'])).exitCode, 2);
  });
}
