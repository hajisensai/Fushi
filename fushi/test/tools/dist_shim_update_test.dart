// Contract of worker_shim.sh `update` and of worker_setup.sh's install
// (docs/specs/2026-10-24-distributed-unit-tests.md §7.2 "自动更新"): the
// worker's installed files are replaced only with the owner's consent
// (AUTO_UPDATE=1), only from the official repository's develop branch (the
// URL is a constant in the shim; these tests point that very URL at a local
// repository with git's url.<base>.insteadOf, the way an owner's git config
// could), never from anything the request names or pushed, only after the
// new scripts parse, and never touching the owner's own files.

import 'dart:io';

import 'package:test/test.dart';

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

void main() {
  late Directory root;
  late String home;
  late String official;
  late String bash;

  /// The fake official repository's develop branch gets [files] (name under
  /// fushi/tool/dist_test -> content; null = this checkout's copy) on top of
  /// the real worker files; returns the commit.
  String publish(Map<String, String?> files) {
    final String dir = '$official/fushi/$_dist';
    Directory(dir).createSync(recursive: true);
    for (final String name in <String>[
      'worker_shim.sh',
      'worker_slot.sh',
      'worker_files.txt',
    ]) {
      if (!File('$dir/$name').existsSync()) {
        File('$_dist/$name').copySync('$dir/$name');
      }
    }
    for (final MapEntry<String, String?> e in files.entries) {
      File('$dir/${e.key}').writeAsStringSync(
        e.value ?? File('$_dist/${e.key}').readAsStringSync(),
      );
    }
    _git(official, <String>['add', '-A']);
    _git(official, <String>['commit', '-q', '--allow-empty', '-m', 'x']);
    return '${_git(official, <String>['rev-parse', 'HEAD']).stdout}'.trim();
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

  setUp(() {
    bash = _bash();
    root = Directory.systemTemp.createTempSync('dist_update_');
    home = _slash('${root.path}/home');
    official = _slash('${root.path}/official');
    Directory(home).createSync();
    Directory(official).createSync();
    _git(official, <String>['init', '-q', '-b', 'develop']);
    // What a partial, shallow clone of it over file:// needs.
    _git(official, <String>['config', 'uploadpack.allowFilter', 'true']);
    _git(official, <String>['config', 'uploadpack.allowAnySHA1InWant', 'true']);
    publish(const <String, String?>{});
    installCurrent();
  });

  tearDown(() => root.deleteSync(recursive: true));

  /// Runs the installed shim ([request] null: by its owner, with [args]).
  ProcessResult shim(String? request, {List<String> args = const <String>[]}) {
    final Map<String, String> env = <String, String>{
      for (final MapEntry<String, String> e in Platform.environment.entries)
        if (e.key != 'SSH_ORIGINAL_COMMAND' && !e.key.startsWith('GIT_CONFIG'))
          e.key: e.value,
      'FUSHI_WORKER_HOME': home,
      'SSH_ORIGINAL_COMMAND': ?request,
      // The official URL, and only it, leads to the fake repository.
      'GIT_CONFIG_COUNT': '1',
      'GIT_CONFIG_KEY_0': 'url.${Uri.directory(official)}.insteadOf',
      'GIT_CONFIG_VALUE_0': _officialUrl,
    };
    return Process.runSync(
      bash,
      <String>['$home/shim', ...args],
      environment: env,
      includeParentEnvironment: false,
    );
  }

  Map<String, String> hello() {
    final ProcessResult r = shim('hello');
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
    for (final String f in <String>['limits', 'path', 'prepare.env', 'pause'])
      f: File('$home/$f').readAsStringSync(),
  };

  void writeOwnerFiles({required bool autoUpdate}) {
    File('$home/limits').writeAsStringSync(
      '# mine\nMIN_FREE_DISK_GB=0\nMAX_SLOTS=1\n'
      '${autoUpdate ? 'AUTO_UPDATE=1\n' : ''}',
    );
    File('$home/path').writeAsStringSync('/opt/mine/bin\n');
    File('$home/prepare.env').writeAsStringSync('MY_SETTING=1\n');
    File('$home/pause').writeAsStringSync('');
  }

  String installed(String name) => File('$home/$name').readAsStringSync();

  test('without the owner\'s AUTO_UPDATE=1 nothing is fetched or replaced', () {
    writeOwnerFiles(autoUpdate: false);
    publish(<String, String?>{
      'worker_slot.sh':
          '${File('$_dist/worker_slot.sh').readAsStringSync()}# v2\n',
    });
    final Map<String, String> before = hello();
    expect(before['auto_update'], 'no');
    expect(before['scripts_version'], matches(RegExp(r'^[0-9a-f]{40}$')));

    final ProcessResult r = shim('update');
    expect(r.exitCode, 2, reason: '${r.stderr}');
    expect('${r.stderr}', contains('auto-update is off'));
    expect(installed('slot.sh'), isNot(contains('# v2')));
    expect(Directory('$home/update').existsSync(), isFalse);
    expect(hello()['scripts_version'], before['scripts_version']);
  });

  test('with it, the official develop\'s worker files are installed; the '
      'owner\'s files stay as they were', () {
    writeOwnerFiles(autoUpdate: true);
    final Map<String, String> owner = ownerFiles();
    final String old = hello()['scripts_version']!;
    final String commit = publish(<String, String?>{
      'worker_slot.sh':
          '${File('$_dist/worker_slot.sh').readAsStringSync()}# v2\n',
    });

    final ProcessResult r = shim('update');
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect('${r.stdout}', contains('updated'));
    expect(installed('slot.sh'), endsWith('# v2\n'));
    final Map<String, String> h = hello();
    expect(h['scripts_version'], isNot(old));
    expect(h['scripts_from'], commit);
    expect(h['auto_update'], 'yes');
    expect(h.containsKey('update_error'), isFalse);
    expect(ownerFiles(), owner);
    // Nothing of the fetch is left behind.
    expect(
      Directory('$home/update').listSync().map(
        (FileSystemEntity e) =>
            e.uri.pathSegments.where((String s) => s.isNotEmpty).last,
      ),
      unorderedEquals(<String>['checked', 'from']),
    );
  });

  test(
    'the request cannot name a source, and a pushed snapshot is not one',
    () {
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
        final ProcessResult r = shim(request);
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
        'worker_slot.sh':
            '${File('$_dist/worker_slot.sh').readAsStringSync()}# v3\n',
      });
      expect(shim('update').exitCode, 0);
      expect(installed('shim'), isNot(contains('pwned')));
      expect(installed('slot.sh'), endsWith('# v3\n'));
      expect(hello()['scripts_from'], commit);
    },
  );

  test('a new script that does not parse replaces nothing and is reported '
      'in hello; a good one later clears it', () {
    writeOwnerFiles(autoUpdate: true);
    final String shimBefore = installed('shim');
    final String slotBefore = installed('slot.sh');
    final String version = hello()['scripts_version']!;
    publish(<String, String?>{
      'worker_slot.sh':
          '${File('$_dist/worker_slot.sh').readAsStringSync()}# v2\n',
      'worker_shim.sh':
          '${File('$_dist/worker_shim.sh').readAsStringSync()}\nif then fi (\n',
    });

    final ProcessResult r = shim('update');
    expect(r.exitCode, 1, reason: '${r.stdout}${r.stderr}');
    expect('${r.stderr}', contains('does not parse'));
    expect(installed('shim'), shimBefore);
    expect(installed('slot.sh'), slotBefore);
    final Map<String, String> h = hello();
    expect(h['scripts_version'], version);
    expect(h['update_error'], contains('worker_shim.sh'));

    // The request is throttled; the owner by hand is not.
    publish(<String, String?>{'worker_shim.sh': null});
    final ProcessResult again = shim('update');
    expect(again.exitCode, 0);
    expect('${again.stdout}', contains('checked'));
    expect(installed('slot.sh'), slotBefore);

    final ProcessResult owner = shim(null, args: <String>['update']);
    expect(owner.exitCode, 0, reason: '${owner.stderr}');
    expect(installed('slot.sh'), endsWith('# v2\n'));
    expect(hello().containsKey('update_error'), isFalse);
  });

  test('a list naming anything but worker files (an owner file, a path) '
      'installs nothing', () {
    writeOwnerFiles(autoUpdate: true);
    final Map<String, String> owner = ownerFiles();
    for (final String bad in <String>[
      'worker_shim.sh shim\nworker_files.txt files.txt\nworker_slot.sh limits\n',
      'worker_shim.sh shim\nworker_files.txt files.txt\nworker_slot.sh ../x.sh\n',
      'worker_shim.sh shim\nworker_files.txt files.txt\n../../x.sh y.sh\n',
      'worker_slot.sh slot.sh\n',
    ]) {
      publish(<String, String?>{'worker_files.txt': bad});
      final ProcessResult r = shim(null, args: <String>['update']);
      expect(r.exitCode, 1, reason: '$bad\n${r.stdout}${r.stderr}');
      expect(ownerFiles(), owner);
      expect(
        installed('files.txt'),
        File('$_dist/worker_files.txt').readAsStringSync(),
      );
    }
  });

  test('worker_setup.sh installs what worker_files.txt lists and sets '
      'AUTO_UPDATE only when asked', () {
    final Directory fakeHome = Directory('${root.path}/setup-home')
      ..createSync();
    ProcessResult setup(List<String> args) => Process.runSync(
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
    expect(setup(const <String>[]).exitCode, 0);
    expect(
      File('$w/shim').readAsStringSync(),
      File('$_dist/worker_shim.sh').readAsStringSync(),
    );
    expect(
      File('$w/slot.sh').readAsStringSync(),
      File('$_dist/worker_slot.sh').readAsStringSync(),
    );
    expect(
      File('$w/files.txt').readAsStringSync(),
      File('$_dist/worker_files.txt').readAsStringSync(),
    );
    expect(File('$w/limits').readAsStringSync(), contains('AUTO_UPDATE=0'));

    File('$w/limits').writeAsStringSync('MAX_SLOTS=3\nAUTO_UPDATE=0\n# mine\n');
    expect(setup(const <String>['--auto-update']).exitCode, 0);
    expect(
      File('$w/limits').readAsStringSync(),
      'MAX_SLOTS=3\n# mine\nAUTO_UPDATE=1\n',
    );
    expect(setup(const <String>[]).exitCode, 0);
    expect(File('$w/limits').readAsStringSync(), contains('AUTO_UPDATE=1'));
    expect(setup(const <String>['--no-auto-update']).exitCode, 0);
    expect(
      File('$w/limits').readAsStringSync(),
      'MAX_SLOTS=3\n# mine\nAUTO_UPDATE=0\n',
    );
    expect(setup(const <String>['--bogus']).exitCode, 2);
  });
}
