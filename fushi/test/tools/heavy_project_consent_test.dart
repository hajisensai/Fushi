// tests-for-changes: fushi/tool/heavy_projects.dart
// tests-for-changes: fushi/tool/test_flow/heavy_project_consent.dart
// tests-for-changes: fushi/tool/test_flow/heavy_project_review.dart
// tests-for-changes: fushi/tool/test_flow/heavy_guest_snapshot.dart
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../tool/sched/sched_dist_job.dart' show SchedJobSource;
import '../../tool/test_flow/heavy_commands.dart';
import '../../tool/test_flow/heavy_guest_snapshot.dart';
import '../../tool/test_flow/heavy_project_consent.dart';
import '../../tool/test_flow/heavy_project_review.dart';

void main() {
  late Directory temp;
  late Directory state;
  late String root;
  late String workers;
  late HeavyProjectStore store;
  late DateTime now;
  const String box = 'https://github.com/example/test-mail.git';

  void put(String path, String text) => File(path)
    ..createSync(recursive: true)
    ..writeAsStringSync(text);

  String git(List<String> args, {String? cwd}) {
    final ProcessResult r = Process.runSync(
      'git',
      <String>[
        '-c',
        'user.name=Fixture Owner',
        '-c',
        'user.email=guest-local@localhost',
        '-c',
        'core.autocrlf=false',
        '-c',
        'commit.gpgsign=false',
        ...args,
      ],
      workingDirectory: cwd ?? root,
      stdoutEncoding: utf8,
    );
    expect(r.exitCode, 0, reason: 'git $args: ${r.stderr}');
    return (r.stdout as String).trim();
  }

  void init(String at) {
    put('$at/package.json', '{"name":"sample"}\n');
    put('$at/.gitignore', 'ignored.env\n');
    put('$at/ok.test.js', 'console.log(1);\n');
    git(<String>['init', '-q'], cwd: at);
    git(<String>[
      'add',
      '--',
      '.gitignore',
      'package.json',
      'ok.test.js',
    ], cwd: at);
    git(<String>['commit', '-q', '-m', 'fixture private history'], cwd: at);
  }

  void config({String mailbox = box, int machines = 1}) {
    put(workers, '{"workers": []}');
    put(
      '${temp.path}/codex.local.json',
      jsonEncode(<String, Object?>{
        'machines': machines,
        'box': mailbox,
        'env': 'asenvcfg_fixture',
      }),
    );
  }

  HeavyProjectReview review({
    String? at,
    List<String> command = const <String>['node', '--test'],
    Map<String, String> env = const <String, String>{},
    bool mayAsk = true,
  }) => heavyReviewProject(
    command,
    cwd: at ?? root,
    environment: env,
    stateDir: state,
    workersConfig: workers,
    mayAsk: mayAsk,
  );

  setUp(() {
    temp = Directory.systemTemp.createTempSync('heavy_project_');
    root = p.join(temp.path, 'sample name');
    state = Directory(p.join(temp.path, 'state'));
    workers = p.join(temp.path, 'workers.local.json');
    now = DateTime.now();
    store = HeavyProjectStore(state, clock: () => now);
    init(root);
    config();
  });
  tearDown(() {
    try {
      temp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows may still hold read-only objects in a temporary Git repository.
    }
  });

  test(
    'no decision, snapshot or prompt for a local-only command or environment',
    () {
      for (final Map<String, String> env in <Map<String, String>>[
        <String, String>{'FUSHI_HEAVY_LEASE': 'nested'},
        <String, String>{'DIST_CHECKOUT': 'worker'},
        <String, String>{'FUSHI_HEAVY': 'off'},
        <String, String>{'CI': 'true'},
        <String, String>{'FUSHI_SCHED_NO_CLOUD': '1'},
        <String, String>{'FUSHI_SCHED_GATE_CODEX': '1'},
        <String, String>{'NODE_OPTIONS': '--require=local'},
      ]) {
        expect(review(env: env), (approved: null, notice: null));
      }
      for (final String cmd in <String>[
        'gradlew assembleDebug',
        'dotnet publish',
        'cmake --build build',
        'cargo build',
        'go test ./...',
        'pytest',
        'node --test --watch',
        'node --test ../outside.js',
        'node --test --import=./local.js',
        'node --test --token=local-secret',
        './node --test',
        'npm run deploy',
      ]) {
        expect(review(command: cmd.split(' ')), (
          approved: null,
          notice: null,
        ), reason: cmd);
      }
      expect(review(mayAsk: false), (approved: null, notice: null));
      File(workers).deleteSync();
      expect(review(), (approved: null, notice: null));
      put(workers, '{}');
      expect(review(), (approved: null, notice: null));
      config();
      File('${temp.path}/codex.local.json').deleteSync();
      expect(review(), (approved: null, notice: null));
      expect(state.existsSync(), isFalse);
    },
  );

  test(
    'no prompt before the first commit, with packed refs or a detached HEAD the repository is recognized',
    () {
      final String empty = p.join(temp.path, 'empty');
      Directory(empty).createSync();
      git(<String>['init', '-q'], cwd: empty);
      put('$empty/package.json', '{}');
      expect(review(at: empty), (approved: null, notice: null));
      expect(state.existsSync(), isFalse);
      git(<String>['pack-refs', '--all']);
      final HeavyProjectRecord first = review().notice!;
      git(<String>['checkout', '-q', '--detach', 'HEAD']);
      expect(HeavyProject.at(root)!.id, first.id);
    },
  );

  test(
    'linked worktrees share one choice, clones, nested repos and a changed origin do not',
    () {
      final String linked = p.join(temp.path, 'linked');
      git(<String>['worktree', 'add', '--quiet', '--detach', linked, 'HEAD']);
      final HeavyProjectRecord first = review().notice!;
      expect(HeavyProject.at(linked)?.id, first.id);
      expect(review(at: linked), (approved: null, notice: null));
      store.decide(first.code, HeavyProjectChoice.allow);
      expect(review(at: linked).approved?.repo.id, 'project-node-${first.id}');
      expect(review(mayAsk: false).approved, isNotNull);
      final String nested = p.join(root, 'child');
      final String other = p.join(temp.path, 'another', 'sample name');
      for (final String dir in <String>[nested, other]) {
        init(dir);
        expect(review(at: dir).notice?.code, isNot(equals(first.code)));
        expect(review(at: dir).approved, isNull);
      }
      final String borrowed = p.join(temp.path, 'borrowed');
      put('$borrowed/.git', File('$linked/.git').readAsStringSync());
      put('$borrowed/package.json', '{}');
      expect(HeavyProject.at(borrowed), isNull);
      expect(review(at: borrowed), (approved: null, notice: null));
      git(<String>[
        'remote',
        'add',
        'origin',
        'https://example.invalid/another.git',
      ]);
      expect(review().notice!.code, isNot(first.code));
      expect(review().approved, isNull);
    },
  );

  test(
    'never displays paths, remotes, command operands or control characters',
    () {
      git(<String>[
        'remote',
        'add',
        'origin',
        'https://example.invalid/origin.git',
      ]);
      final HeavyProjectRecord first = review(
        command: <String>['node', '--test', 'ok.test.js'],
      ).notice!;
      final String notice = heavyProjectNotice(first);
      expect(first.name, 'sample_name');
      expect(first.task, 'node --test');
      expect(first.code, matches(RegExp(r'^[a-f0-9]{12}$')));
      for (final String s in <String>[notice, jsonEncode(first.toJson())]) {
        for (final String value in <String>[
          temp.path,
          'origin.git',
          'ok.test.js',
          'github.com',
          'test-mail',
          'asenvcfg',
        ]) {
          expect(s, isNot(contains(value)));
        }
      }
      expect(notice, contains('未提交'));
      expect(notice, contains('未选择不上传'));
      expect(heavyProjectLabel('好\n名"${r'$'}(secret)\u202e'), '好_名___secret__');
      expect(heavyProjectLabel('🦋' * 70).length, 48);
      expect(store.list().single.choice, HeavyProjectChoice.pending);
      expect(Directory('${state.path}/guest').existsSync(), isFalse);
      expect(review(), (approved: null, notice: null));
    },
  );

  test(
    'unanswered, deferred, local and reset have distinct per-project behavior',
    () {
      final HeavyProject project = HeavyProject.at(root)!;
      final HeavyProjectCloud cloud = HeavyProjectCloud.read(workers)!;
      HeavyProjectRecord? ask() => store.notice(project, cloud, 'node --test');
      final String code = ask()!.code;
      now = now.add(const Duration(hours: 23, minutes: 59));
      expect(ask(), isNull);
      now = now.add(const Duration(minutes: 1));
      expect(ask()!.code, code);
      store.decide(code, HeavyProjectChoice.later);
      now = now.add(const Duration(days: 6, hours: 23));
      expect(ask(), isNull);
      now = now.add(const Duration(hours: 1));
      expect(ask()!.code, code);
      store.decide(code, HeavyProjectChoice.local);
      now = now.add(const Duration(days: 365));
      expect(ask(), isNull);
      expect(review(), (approved: null, notice: null));
      store.decide(code, HeavyProjectChoice.pending);
      expect(ask()!.choice, HeavyProjectChoice.pending);
      for (final String invalid in <String>[
        '',
        code.substring(0, 5),
        'bbbbbbbbbbbb',
        '../$code',
      ]) {
        expect(
          () => store.decide(invalid, HeavyProjectChoice.allow),
          throwsFormatException,
        );
      }
      expect(store.list().single.allowed, isFalse);
    },
  );

  test(
    'a session can use a mounted Claude mailbox with matching GitHub identity alongside Codex',
    () {
      const String mounted =
          'http://local_proxy@127.0.0.1:8090/git/Owner/Private.git';
      void claude(
        String url, {
        String? identity = 'owner/private',
        bool session = true,
      }) {
        put(
          '${temp.path}/cloud.local.json',
          jsonEncode(<String, Object?>{
            'machines': 1,
            'box': url,
            'fireUrl':
                'https://api.anthropic.com/v1/claude_code/routines/test/fire',
            'tokenFile': '${temp.path}/test.secret',
            if (session) 'desk': 'd20261225xabcdef01',
            if (identity != null) 'projectRepository': identity,
          }),
        );
      }

      claude(mounted, identity: null);
      expect(review(), (approved: null, notice: null));
      claude(mounted, session: false);
      expect(review(), (approved: null, notice: null));
      claude(mounted, identity: 'someone/private');
      expect(review(), (approved: null, notice: null));
      claude('https://example.invalid/git/owner/private.git');
      expect(review(), (approved: null, notice: null));
      claude(mounted);
      final HeavyProjectRecord both = review().notice!;
      expect(both.providers, 'Claude / Codex');
      expect(heavyProjectNotice(both), isNot(contains('local_proxy')));
      store.decide(both.code, HeavyProjectChoice.allow);
      expect(review().approved, isNotNull);
      claude('https://github.com/owner/private.git', identity: null);
      expect(review().notice!.code, isNot(both.code));
    },
  );

  test(
    'a changed destination invalidates approval, an account renewal or slot count does not',
    () {
      final HeavyProjectRecord r = review().notice!;
      store.decide(r.code, HeavyProjectChoice.allow);
      config(machines: 2);
      expect(review().approved, isNotNull);
      expect(
        review(env: <String, String>{'NODE_OPTIONS': 'local'}).approved,
        isNull,
      );
      config(mailbox: 'https://github.com/example/changed.git');
      expect(review(mayAsk: false).approved, isNull);
      final HeavyProjectRecord changed = review().notice!;
      expect(changed.code, isNot(r.code));
      expect(
        () => store.decide(r.code, HeavyProjectChoice.allow),
        throwsFormatException,
      );
      store.decide(changed.code, HeavyProjectChoice.local);
      config();
      expect(review(), (approved: null, notice: null));
    },
  );

  test('a damaged file or a checked-in policy cannot authorize anything', () {
    final HeavyProjectRecord r = review().notice!;
    store.decide(r.code, HeavyProjectChoice.allow);
    final HeavyProjectStore nested = HeavyProjectStore(
      Directory('$root/state'),
    );
    final File record = File('${store.dir.path}/${r.id}.json');
    put('${nested.dir.path}/${r.id}.json', record.readAsStringSync());
    expect(nested.read(r.id), isNull);
    expect(
      () => nested.decide(r.code, HeavyProjectChoice.allow),
      throwsFormatException,
    );
    final Map<String, Object?> valid = store.list().single.toJson();
    for (final String bad in <String>[
      '{',
      jsonEncode(<String, Object?>{...valid, 'name': 'alert\nanything'}),
      jsonEncode(<String, Object?>{...valid, 'choice': 'yes'}),
      jsonEncode(<String, Object?>{...valid, 'id': 'a' * 32}),
      jsonEncode(<String, Object?>{...valid, 'destination': box}),
    ]) {
      record.writeAsStringSync(bad);
      expect(review(mayAsk: false).approved, isNull);
    }
    expect(review().notice!.choice, HeavyProjectChoice.pending);
  });

  test(
    'approval gates construction and transfer of a single anonymous snapshot with no history',
    () async {
      final HeavyProjectRecord pending = review().notice!;
      final HeavyGuestRepo repo = heavyGuestRepo('project-node-${pending.id}')!;
      final Directory guest = Directory('${state.path}/guest');
      final List<String> log = <String>[];
      Future<SchedJobSource?> source() =>
          heavyGuestSource(root, repo, guest, log.add, workersConfig: workers);
      expect(await source(), isNull);
      expect(guest.existsSync(), isFalse);
      store.decide(pending.code, HeavyProjectChoice.allow);
      final String head = git(<String>['rev-parse', 'HEAD']);
      put('$root/ok.test.js', 'console.log(2);\n');
      put('$root/new.js', 'new\n');
      put('$root/ignored.env', 'local\n');
      final SchedJobSource? data = await source();
      expect(data, isNotNull, reason: log.join('\n'));
      final snap = data!.snapshot;
      expect(snap.guest, isTrue);
      expect(snap.commit, snap.base);
      expect(snap.commit, isNot(head));
      final String meta = git(<String>[
        'cat-file',
        '-p',
        snap.commit,
      ], cwd: snap.repoRoot);
      expect(meta, contains('scheduler@localhost'));
      for (final String value in <String>[
        'parent ',
        head,
        'Fixture Owner',
        'fixture private history',
        'guest-local',
      ]) {
        expect(meta, isNot(contains(value)));
      }
      final String files = git(<String>[
        'ls-tree',
        '-r',
        '--name-only',
        snap.commit,
      ], cwd: snap.repoRoot);
      expect(files, contains('new.js'));
      expect(files, isNot(contains('ignored.env')));
      expect(
        git(<String>['show', '${snap.commit}:ok.test.js'], cwd: snap.repoRoot),
        'console.log(2);',
      );
      expect(git(<String>['rev-parse', 'HEAD']), head);
      expect(git(<String>['diff', '--cached', '--name-only']), isEmpty);
      final String node = HeavyProjectCloud.read(workers)!.nodes.keys.single;
      bool permitted({
        String? directory,
        String? target,
        String? nodeName,
        String? actualBox,
        String? commit,
        String? tree,
      }) => heavyProjectMayUpload(
        repoId: repo.id,
        root: directory ?? root,
        stateDir: state,
        workersConfig: workers,
        snapshotRepo: target ?? snap.repoRoot,
        snapshotCommit: commit ?? snap.commit,
        snapshotTree: tree ?? snap.tree,
        nodeName: nodeName ?? node,
        mailbox: actualBox ?? box,
      );
      expect(permitted(), isTrue);
      expect(permitted(commit: head), isFalse);
      expect(permitted(tree: 'a' * 40), isFalse);
      expect(permitted(directory: temp.path), isFalse);
      expect(permitted(target: root), isFalse);
      expect(permitted(nodeName: 'unrelated'), isFalse);
      expect(
        permitted(actualBox: 'https://github.com/example/other.git'),
        isFalse,
      );
      store.decide(pending.code, HeavyProjectChoice.local);
      expect(permitted(), isFalse);
      expect(await source(), isNull);
      store.decide(pending.code, HeavyProjectChoice.allow);
      expect(
        permitted(),
        isFalse,
        reason: 'a regrant does not revive the old receipt',
      );
      expect(await source(), isNotNull);
      expect(permitted(), isTrue);
    },
  );

  test(
    'private file names, tracked secrets and submodules withhold the whole project',
    () async {
      for (final String file in <String>[
        '.ssh/config',
        'src/.aws/credentials',
        '.CLAUDE/settings.json',
        '.git-credentials',
        '.venv/pyvenv.cfg',
        'messages.sqlite',
        'release.token',
        'secrets.json',
        'folder\\auth.json',
        'private.KDBX',
      ]) {
        expect(heavyProjectPrivatePath(file), isTrue, reason: file);
      }
      final HeavyProjectRecord r = review().notice!;
      store.decide(r.code, HeavyProjectChoice.allow);
      final HeavyGuestRepo repo = review().approved!.repo;
      Future<SchedJobSource?> source() => heavyGuestSource(
        root,
        repo,
        Directory('${state.path}/guest'),
        (String _) {},
        workersConfig: workers,
      );
      put('$root/.env', 'fixture');
      git(<String>['add', '--', '.env']);
      git(<String>['commit', '-q', '-m', 'restricted']);
      expect(await source(), isNull);
      File('$root/.env').deleteSync();
      expect(await source(), isNotNull);
      put('$root/ios/AuthKey_ABC123.p8', 'fixture');
      expect(await source(), isNull);
      File('$root/ios/AuthKey_ABC123.p8').deleteSync();
      put('$root/.aws/credentials', 'fixture');
      expect(await source(), isNull);
      File('$root/.aws/credentials').deleteSync();
      final String child = p.join(root, 'embedded');
      init(child);
      expect(await source(), isNull);
    },
  );
}
