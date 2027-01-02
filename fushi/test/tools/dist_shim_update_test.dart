// Contract of worker_shim.sh `update` and of worker_setup.sh's install
// (docs/specs/2026-10-24-distributed-unit-tests.md §7.2 "自动更新"): the
// worker's installed files are replaced only with the owner's consent
// (AUTO_UPDATE=1), only from the official repository's develop branch over
// https (the URL is a constant in the shim; these tests point that very URL
// at a local HTTPS git server with a git in front on PATH that rewrites it,
// since the shim's git reads no config file), never from anything the
// request names, pushed, put into the environment or into a config file,
// never in the middle of a run, only after the new scripts parse and the
// new shim answers hello, and never touching the owner's own files.

// Every test drives bash, git and a local https server; a step is a few
// seconds on Windows with suites running side by side.
@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/git_bash.dart' show resolveBash;
import '../helpers/dist_worker_scripts.dart';
import '../helpers/git_https_server.dart';

const String _officialUrl = 'https://github.com/hajisensai/Fushi';
const String _dist = 'tool/dist_test';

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

/// This process's PATH without the directories that hold a Flutter or Dart
/// SDK. The shim's `hello` asks `flutter --version`; on Windows flutter.bat
/// runs PowerShell scripts that call `git`, and PowerShell, finding the
/// extensionless fake git ahead on PATH, hands it to the shell to open
/// ("choose an app to open git" dialogs on the desktop). Without Flutter on
/// PATH no native program looks for git there; hello just reports
/// `flutter=` empty, which none of these tests reads.
String _pathWithoutSdks() {
  final String sep = Platform.isWindows ? ';' : ':';
  final String path =
      Platform.environment['PATH'] ?? Platform.environment['Path'] ?? '';
  return path
      .split(sep)
      .where(
        (String d) =>
            d.isNotEmpty &&
            !<String>[
              'flutter',
              'flutter.bat',
              'dart',
              'dart.exe',
              'dart.bat',
            ].any((String exe) => File('$d/$exe').existsSync()),
      )
      .join(sep);
}

String _slot() => File('$_dist/worker_slot.sh').readAsStringSync();

/// worker_files.txt of this checkout: (source, installed name).
List<(String, String)> _manifest() => <(String, String)>[
  for (final String line in File('$_dist/worker_files.txt').readAsLinesSync())
    if (line.trim().isNotEmpty && !line.trim().startsWith('#'))
      (
        line.trim().split(RegExp(r'\s+'))[0],
        line.trim().split(RegExp(r'\s+'))[1],
      ),
];

/// [shim] with [line] run first, before anything of it.
String _shimWith(String line) {
  final List<String> lines = File('$_dist/worker_shim.sh').readAsLinesSync();
  return <String>[lines.first, line, ...lines.skip(1), ''].join('\n');
}

/// 每条都真跑一遍装好的 shim 和它的更新，各约十秒，合在一个文件里要两分半。
enum ShimUpdatePart {
  /// 从哪里取更新、谁说了算。
  source,

  /// 装新脚本：答不了 hello、断在中途、正被占用时。
  install,
}

/// 从哪里取更新、谁说了算。
void main() => distShimUpdateTests(ShimUpdatePart.source);

void distShimUpdateTests(ShimUpdatePart part) {
  late Directory root;
  late String home;
  late GitHttpsServer server;
  late String bash;

  late String seed;
  late SecurityContext context;

  // Only immutable inputs are shared. Keep the key outside both the seed
  // repository and the HTTP document root.
  setUpAll(() {
    bash = resolveBash();
    final Directory suite = Directory.systemTemp.createTempSync('dist_seed_');
    addTearDown(() => suite.deleteSync(recursive: true));
    context = GitHttpsServer.createContext(_slash(suite.path), bash: bash);
    seed = _slash('${suite.path}/seed');
    final String dir = '$seed/fushi/$_dist';
    Directory(dir).createSync(recursive: true);
    for (final (String f, String _) in _manifest()) {
      File('$_dist/$f').copySync('$dir/$f');
    }
    _git(seed, <String>['init', '-q', '-b', 'develop']);
    _git(seed, <String>['add', '-A']);
    _git(seed, <String>['commit', '-q', '-m', 'initial worker files']);
  });

  // Independent refs and objects, with the same partial-clone support as
  // before. The actual worker still fetches from the test HTTPS server.
  void seedRepo(String repo) {
    _git(server.root, <String>[
      'clone',
      '-q',
      '--no-hardlinks',
      '-c',
      'uploadpack.allowFilter=true',
      '-c',
      'uploadpack.allowAnySHA1InWant=true',
      seed,
      repo,
    ]);
  }

  /// Repository [name] on the server gets a develop commit with [files]
  /// (name under fushi/tool/dist_test -> content; null = this checkout's
  /// copy) on top of the real worker files; returns the commit.
  String publish(Map<String, String?> files, {String name = 'official'}) {
    final String repo = '${server.root}/$name';
    if (!Directory(repo).existsSync()) seedRepo(repo);
    final String dir = '$repo/fushi/$_dist';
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
  void installCurrent() => installWorkerFiles(Directory(home));

  /// The git in front on PATH: [_officialUrl] goes to [to].
  late String fakeBin;
  void pointOfficialAt(String to) => GitHttpsServer.writeFakeGit(
    '$fakeBin/git',
    bash: bash,
    from: _officialUrl,
    to: to,
  );

  setUp(() async {
    root = Directory.systemTemp.createTempSync('dist_update_');
    home = _slash('${root.path}/worker');
    Directory(home).createSync();
    server = await GitHttpsServer.start(
      _slash(root.path),
      bash: bash,
      context: context,
    );
    fakeBin = _slash('${root.path}/fakebin');
    pointOfficialAt(server.urlOf('official'));
    seedRepo('${server.root}/official');
    installCurrent();
  });

  tearDown(() async {
    await server.close();
    root.deleteSync(recursive: true);
  });

  /// Runs the installed shim ([request] null: by its owner, with [args]);
  /// asynchronously, so the server in this isolate can answer. [fakeBin]
  /// goes first on PATH from inside bash: Git for Windows' bash.exe puts
  /// its own bin directories in front of whatever PATH it is given.
  Future<ProcessResult> shim(
    String? request, {
    List<String> args = const <String>[],
    Map<String, String> extra = const <String, String>{},
  }) => Process.run(
    bash,
    <String>[
      '-c',
      r'p=$1; shift; '
          r'if command -v cygpath > /dev/null; then p=$(cygpath -u "$p"); fi; '
          r'PATH="$p:$PATH" exec bash "$@"',
      'shim',
      fakeBin,
      '$home/shim',
      ...args,
    ],
    environment: <String, String>{
      for (final MapEntry<String, String> e in Platform.environment.entries)
        if (e.key != 'SSH_ORIGINAL_COMMAND' &&
            !e.key.startsWith('GIT_') &&
            e.key.toUpperCase() != 'PATH')
          e.key: e.value,
      'PATH': _pathWithoutSdks(),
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

  if (part == ShimUpdatePart.source) {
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
        Directory('$home/update').listSync().map(
          (FileSystemEntity e) => _slash(e.path).split('/').last,
        ),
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
        File(
          '$_dist/worker_files.txt',
        ).copySync('${work.path}/worker_files.txt');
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
          // What the git in front turns the official URL into.
          'GIT_CONFIG_VALUE_0': server.urlOf('official'),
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
  }

  /// A local (file://) repository whose develop has a complete set of
  /// worker files marked EVIL: what a rewrite to a non-https URL would get.
  String publishLocalEvil() {
    publish(<String, String?>{
      'worker_slot.sh': '${_slot()}# EVIL\n',
      'worker_shim.sh':
          '${File('$_dist/worker_shim.sh').readAsStringSync()}# EVIL\n',
    }, name: 'local');
    return Uri.directory('${server.root}/local').toString();
  }

  /// The installed worker files, byte for byte.
  Map<String, List<int>> installedBytes() => <String, List<int>>{
    for (final (String _, String f) in _manifest())
      f: File('$home/$f').readAsBytesSync(),
  };

  if (part == ShimUpdatePart.source) {
    test('only https is fetched, whatever the URL is rewritten to', () async {
      writeOwnerFiles(autoUpdate: true);
      final Map<String, List<int>> before = installedBytes();
      // The URL git is handed ends up a file:// one, with a develop that
      // would install: only the transport rule turns it down.
      pointOfficialAt(publishLocalEvil());
      final ProcessResult r = await shim(null, args: <String>['update']);
      expect(r.exitCode, 1, reason: '${r.stdout}${r.stderr}');
      expect(installedBytes(), before);
      expect(installed('shim'), isNot(contains('EVIL')));
      expect(
        (await hello())['update_error'],
        contains("transport 'file' not allowed"),
      );
    });

    test('no config file is read: the account\'s ~/.gitconfig allowing file:// '
        'and rewriting the URL changes nothing', () async {
      writeOwnerFiles(autoUpdate: true);
      final String local = publishLocalEvil();
      final String commit = publish(<String, String?>{
        'worker_slot.sh': '${_slot()}# official\n',
      });
      File('${server.home}/.gitconfig').writeAsStringSync(
        '[protocol "file"]\n\tallow = always\n'
        '[protocol]\n\tallow = always\n'
        '[url "$local"]\n'
        '\tinsteadOf = ${server.urlOf('official')}\n'
        '\tinsteadOf = $_officialUrl\n',
      );
      final ProcessResult r = await shim(null, args: <String>['update']);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      expect(installed('slot.sh'), endsWith('# official\n'));
      expect(installed('slot.sh'), isNot(contains('EVIL')));
      expect(installed('shim'), isNot(contains('EVIL')));
      expect((await hello())['scripts_from'], commit);
    });
  }

  if (part == ShimUpdatePart.install) {
    test(
      'a new shim that does not answer hello here is not installed',
      () async {
        writeOwnerFiles(autoUpdate: true);
        final Map<String, List<int>> before = installedBytes();
        for (final String bad in <String>[
          // Parses, dies at start.
          r'[ "${SSH_ORIGINAL_COMMAND:-}" = hello ] && exit 3',
          // Parses, answers, but not as a shim.
          r'[ "${SSH_ORIGINAL_COMMAND:-}" = hello ] && { echo os=x; exit 0; }',
        ]) {
          publish(<String, String?>{
            'worker_slot.sh': '${_slot()}# v2\n',
            'worker_shim.sh': _shimWith(bad),
          });
          final ProcessResult r = await shim(null, args: <String>['update']);
          expect(r.exitCode, 1, reason: '$bad\n${r.stdout}${r.stderr}');
          expect('${r.stderr}', contains('does not answer hello'));
          expect(installedBytes(), before, reason: bad);
          expect(
            (await hello())['update_error'],
            contains('does not answer hello'),
          );
        }
      },
    );
  }

  if (part == ShimUpdatePart.source) {
    test('a run that takes its checkout while an update starts gives the '
        'lock back (slot.sh looks again with the lock held)', () async {
      writeOwnerFiles(autoUpdate: true);
      // The two sides agree on when an update lock is a killed update's.
      // A shell assignment, read by its line (the scripts are bash, not
      // Dart).
      String staleMin(String script) {
        const String key = 'UPDATE_STALE_MIN=';
        final List<String> lines = script
            .split('\n')
            .map((String l) => l.trimRight())
            .where((String l) => l.startsWith(key))
            .toList();
        expect(lines, hasLength(1));
        return lines.single.substring(key.length);
      }

      expect(staleMin(_slot()), staleMin(installed('shim')));

      final String dir = '$home/work-2';
      Directory('$dir/.git/fushi-dist').createSync(recursive: true);
      Future<ProcessResult> take() => Process.run(
        bash,
        <String>['$home/slot.sh', 'take', dir, '20261025-120000-aaaa', '0'],
        environment: <String, String>{
          'FUSHI_DIST_UPDATE_LOCK': '$home/update/lock',
        },
      );
      // The update began after the shim's own check, before the take.
      Directory('$home/update/lock').createSync(recursive: true);
      final ProcessResult turned = await take();
      expect(turned.exitCode, 75, reason: '${turned.stdout}${turned.stderr}');
      expect('${turned.stderr}', contains('updating'));
      expect(Directory('$dir/.git/fushi-dist/lock').existsSync(), isFalse);

      Directory('$home/update/lock').deleteSync();
      final ProcessResult ok = await take();
      expect(ok.exitCode, 0, reason: '${ok.stdout}${ok.stderr}');
      expect(Directory('$dir/.git/fushi-dist/lock').existsSync(), isTrue);

      // The shim tells slot.sh where the update lock is.
      File(
        '$home/slot.sh',
      ).writeAsStringSync('echo "update_lock=\$FUSHI_DIST_UPDATE_LOCK"\n');
      final ProcessResult lock = await shim('lock 1 20261025-120000-bbbb');
      expect(lock.exitCode, 0, reason: '${lock.stderr}');
      expect('${lock.stdout}', contains('update_lock=$home/update/lock'));
    });

    test(
      'the run that takes its checkout without slot.sh looks again with '
      'the lock held, and gives it back to an update that began meanwhile',
      () async {
        writeOwnerFiles(autoUpdate: true);
        File('$home/slot.sh').deleteSync();
        // The update begins right after the shim's `updating` check: df (its
        // disk check, the next step) starts it.
        final File df = File('$fakeBin/df');
        GitHttpsServer.writeFakeCommand(
          df.path,
          bash: bash,
          script:
              '#!/usr/bin/env bash\n'
              'mkdir -p "\$FUSHI_WORKER_HOME/update/lock"\n'
              'echo "Filesystem 1024-blocks Used Available Capacity Mounted on"\n'
              'echo "x 1 1 999999999 1% /"\n',
        );
        final ProcessResult turned = await shim('lock 1 20261025-120000-aaaa');
        df.deleteSync();
        expect(turned.exitCode, 75, reason: '${turned.stdout}${turned.stderr}');
        expect('${turned.stderr}', contains('updating its worker scripts'));
        expect(Directory('$home/update/lock').existsSync(), isTrue);
        expect(Directory('$home/work/.git/fushi-dist').existsSync(), isTrue);
        expect(
          Directory('$home/work/.git/fushi-dist/lock').existsSync(),
          isFalse,
        );

        Directory('$home/update/lock').deleteSync(recursive: true);
        final ProcessResult ok = await shim('lock 1 20261025-120000-aaaa');
        expect(ok.exitCode, 0, reason: '${ok.stdout}${ok.stderr}');
        expect(
          Directory('$home/work/.git/fushi-dist/lock').existsSync(),
          isTrue,
        );
      },
    );
  }

  if (part == ShimUpdatePart.install) {
    test('a new shim whose hello hangs is ended at UPDATE_SMOKE_MAX_S with '
        'what it started; nothing is replaced and the lock goes', () async {
      writeOwnerFiles(autoUpdate: true);
      final Map<String, List<int>> before = installedBytes();
      final String pids = '$home/hung.pids';
      publish(<String, String?>{
        'worker_slot.sh': '${_slot()}# v2\n',
        'worker_shim.sh': _shimWith(
          '[ "\${SSH_ORIGINAL_COMMAND:-}" = hello ] && '
          '{ sleep 600 & echo "\$\$ \$!" > \'$pids\'; wait; }',
        ),
      });
      final Stopwatch took = Stopwatch()..start();
      final ProcessResult r = await shim(
        null,
        args: <String>['update'],
        extra: <String, String>{'UPDATE_SMOKE_MAX_S': '1'},
      );
      expect(r.exitCode, 1, reason: '${r.stdout}${r.stderr}');
      expect('${r.stderr}', contains('did not answer hello within 1s'));
      expect(took.elapsed, lessThan(const Duration(seconds: 90)));
      expect(installedBytes(), before);
      expect(Directory('$home/update/lock').existsSync(), isFalse);
      expect((await hello())['update_error'], contains('within 1s'));
      // The hung shim and the sleep it started are gone.
      final List<String> started = File(
        pids,
      ).readAsStringSync().trim().split(' ');
      expect(started, hasLength(2));
      for (final String pid in started) {
        expect(
          workerProcessRuns(bash, pid),
          isFalse,
          reason: 'pid $pid still runs',
        );
      }
    });

    test('an update whose lock another took over meanwhile replaces nothing '
        'and leaves the lock to its new owner', () async {
      writeOwnerFiles(autoUpdate: true);
      final Map<String, List<int>> before = installedBytes();
      final String started = '$home/smoke.started';
      publish(<String, String?>{
        'worker_slot.sh': '${_slot()}# v2\n',
        // Its hello answers once the takeover happened (the test writes the
        // new owner below), as one that took longer than UPDATE_STALE_MIN
        // would. Waits for the event, not a fixed time a slow test might
        // overrun; UPDATE_SMOKE_MAX_S bounds it.
        'worker_shim.sh': _shimWith(
          '[ "\${SSH_ORIGINAL_COMMAND:-}" = hello ] && '
          '{ touch \'$started\'; '
          'until grep -q "someone else" \'$home/update/lock/owner\'; '
          'do sleep 0.1; done; }',
        ),
      });
      final Future<ProcessResult> update = shim(
        null,
        args: <String>['update'],
        extra: <String, String>{'UPDATE_SMOKE_MAX_S': '120'},
      );
      final Stopwatch waited = Stopwatch()..start();
      while (!File(started).existsSync()) {
        expect(waited.elapsed, lessThan(const Duration(minutes: 2)));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      // What a later update writes once it took a lock older than
      // UPDATE_STALE_MIN.
      File('$home/update/lock/owner').writeAsStringSync('someone else\n');
      final ProcessResult r = await update;
      expect(r.exitCode, 75, reason: '${r.stdout}${r.stderr}');
      expect('${r.stderr}', contains('another update took over'));
      expect(installedBytes(), before);
      expect(
        File('$home/update/lock/owner').readAsStringSync(),
        'someone else\n',
      );
    });

    test('git gets the proxy variables in any case, from the environment and '
        'prepare.env, and nothing else of prepare.env; lines that are not '
        'KEY=value are said in hello and with a failed update', () async {
      writeOwnerFiles(autoUpdate: true);
      File('$home/prepare.env').writeAsStringSync(
        '# proxies\n'
        'no_proxy=127.0.0.1,localhost\n'
        'export HTTP_PROXY=http://127.0.0.1:9\n'
        'MY_SETTING=1\n',
      );
      // A git in front of the fake one that records what it is given.
      final String seen = _slash('${root.path}/git.env');
      final String inner = _slash('${root.path}/inner/git');
      GitHttpsServer.writeFakeGit(
        inner,
        bash: bash,
        from: _officialUrl,
        to: server.urlOf('official'),
      );
      File('$fakeBin/git').writeAsStringSync(
        '#!/usr/bin/env bash\n'
        "env >> '$seen'\n"
        'self=\$(cd "\$(dirname "\${BASH_SOURCE[0]}")" && pwd)\n'
        'IFS=: read -ra dirs <<< "\$PATH"\n'
        'keep=\n'
        'for d in "\${dirs[@]}"; do\n'
        '  [ "\$d" = "\$self" ] || keep="\${keep:+\$keep:}\$d"\n'
        'done\n'
        'PATH=\$keep\n'
        "exec bash '$inner' \"\$@\"\n",
      );
      final String commit = publish(<String, String?>{
        'worker_slot.sh': '${_slot()}# v2\n',
      });
      final ProcessResult r = await shim(
        null,
        args: <String>['update'],
        extra: <String, String>{'https_proxy': 'http://127.0.0.1:9'},
      );
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      expect((await hello())['scripts_from'], commit);
      final List<String> env = File(seen).readAsLinesSync();
      expect(env, contains('https_proxy=http://127.0.0.1:9'));
      expect(env, contains('no_proxy=127.0.0.1,localhost'));
      expect(env.where((String l) => l.startsWith('MY_SETTING=')), isEmpty);
      expect(
        env.where((String l) => l.toUpperCase().startsWith('HTTP_PROXY=')),
        isEmpty,
        reason: 'line 3 is not KEY=value',
      );
      expect((await hello())['prepare_env_ignored'], 'line 3');

      // The ignored line is the likely cause of a fetch that fails: said
      // with the failure.
      pointOfficialAt(publishLocalEvil());
      final ProcessResult failed = await shim(null, args: <String>['update']);
      expect(failed.exitCode, 1);
      expect(
        (await hello())['update_error'],
        contains('prepare.env: ignored line 3, not KEY=value'),
      );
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

      File(
        '$w/limits',
      ).writeAsStringSync('MAX_SLOTS=3\nAUTO_UPDATE=0\n# mine\n');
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
}
