// Another registered repository's work (tool/test_flow/heavy_guest.dart,
// heavy_guest_snapshot.dart): which checkout a command is about, what of it
// other machines may run, whether it stays here for being warm, and the
// snapshot they get. tests-for-changes: fushi/tool/heavy.dart
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_client.dart' show schedDelegateKnows;
import '../../tool/sched/sched_model.dart' show SchedJobKind;
import '../../tool/sched/sched_dist_job.dart' show SchedJobSource;
import '../../tool/sched/sched_work.dart';
import '../../tool/test_flow/heavy_commands.dart';
import '../../tool/test_flow/heavy_guest.dart';
import '../../tool/test_flow/heavy_guest_snapshot.dart';
import '../../tool/test_flow/host_native_libs.dart';

void main() {
  late Directory tmp;
  late String repo;

  String slash(String s) => s.replaceAll(r'\', '/');

  void put(String path, String text) => File(path)
    ..createSync(recursive: true)
    ..writeAsStringSync(text);

  /// The marker files of the first registered repository under [root].
  void guestTree(String root) {
    for (final String m in kHeavyGuestRepos.first.markers) {
      put('$root/$m', 'x\n');
    }
    put('$root/Cargo.toml', '[workspace]\n');
    put('$root/Cargo.lock', 'lock\n');
  }

  String git(List<String> args, {String? at}) {
    final ProcessResult r = Process.runSync('git', <String>[
      '-c',
      'user.name=t',
      '-c',
      'user.email=t@localhost',
      '-c',
      'core.autocrlf=false',
      ...args,
    ], workingDirectory: at ?? repo);
    expect(r.exitCode, 0, reason: 'git $args: ${r.stderr}');
    return '${r.stdout}'.trim();
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('heavy_guest_');
    repo = slash('${tmp.path}/layout');
    guestTree(repo);
    Directory('$repo/.git').createSync();
  });
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // git's read-only objects on Windows; the OS temp cleaner gets them.
    }
  });

  HeavyGuestTarget? target(List<String> command, {String? cwd}) =>
      heavyGuestTarget(command, cwd: cwd ?? repo);
  HeavyGuestCommand cargo(
    String command, {
    Map<String, String> env = const <String, String>{},
    bool checkOnly = false,
  }) {
    final List<String> words = command.split(' ');
    return heavyGuestCommand(
      words,
      target(words)!,
      environment: env,
      checkOnly: checkOnly,
    );
  }

  test('the checkout is the one the command names, worktrees too', () {
    expect(target(<String>['cargo', 'test'])!.root, repo);
    expect(
      target(<String>['cargo', 'test'], cwd: '$repo/crates/fl_engine')!.dir,
      'crates/fl_engine',
    );
    final String wt = slash('${tmp.path}/wt');
    guestTree(wt);
    put('$wt/.git', 'gitdir: $repo/.git/worktrees/wt\n');
    final String elsewhere = slash('${tmp.path}/fushi');
    put('$elsewhere/.git/HEAD', '');
    for (final List<String> manifest in <List<String>>[
      <String>['--manifest-path', '$wt/Cargo.toml'],
      <String>['--manifest-path=$wt/Cargo.toml'],
    ]) {
      for (final String cwd in <String>[elsewhere, repo]) {
        final HeavyGuestTarget t = target(<String>[
          'cargo',
          'test',
          ...manifest,
          'probe',
        ], cwd: cwd)!;
        expect((t.root, t.dir), (wt, ''), reason: cwd);
      }
    }
    expect(
      target(<String>['node', 'tools/local_gate.mjs'])!.script,
      'tools/local_gate.mjs',
    );
    expect(
      target(<String>[
        'node',
        '$wt/tools/preverify.mjs',
        'x',
      ], cwd: elsewhere)!.root,
      wt,
    );
  });

  test('anything else is not one', () {
    final String other = slash('${tmp.path}/other');
    put('$other/.git/HEAD', '');
    put('$other/Cargo.toml', '');
    expect(target(<String>['cargo', 'test'], cwd: other), isNull);
    expect(target(<String>['cargo', 'fmt']), isNull);
    expect(target(<String>['cargo', '--version']), isNull);
    expect(target(<String>['node', 'tools/other.mjs']), isNull);
    expect(target(<String>['node', '-e', 'tools/local_gate.mjs']), isNull);
    // Its checkouts are not this repository's, nor is a strange directory.
    expect(heavyIsOwnCheckout(repo), isFalse);
    expect(heavyIsOwnCheckout(other), isFalse);
    expect(heavyIsOwnCheckout(Directory('..').absolute.path), isTrue);
  });

  test('tests with a filter, clippy, check and a build that is only to compile '
      'may go to another machine', () {
    final HeavyGuestCommand one = cargo(
      'cargo t -p fl_engine --test probe -j 4 case_a -- --nocapture',
    );
    expect(one.here, isNull);
    expect(one.filtered, isTrue);
    expect(one.verb, 'test');
    expect(one.args, <String>[
      '--package=fl_engine',
      '--test=probe',
      'case_a',
      '--',
      '--nocapture',
    ]);
    for (final String c in <String>[
      'cargo test --workspace',
      'cargo clippy --all-targets -- -D warnings',
      'cargo check --workspace',
      'cargo test -- case_a',
    ]) {
      expect(cargo(c).here, isNull, reason: c);
    }
    expect(cargo('cargo build', checkOnly: true).here, isNull);
    expect(cargo('cargo.exe test').here, isNull);
    expect(cargo('cargo test -- case_a').filtered, isTrue);
    expect(cargo('cargo test -- --nocapture').filtered, isFalse);
  });

  test('what only this machine can run says why', () {
    put('$repo/crates/a/tests/win.rs', '#![cfg(windows)]\n');
    for (final (String, String) c in <(String, String)>[
      ('cargo build', 'for use here'),
      ('cargo run -p fl_host', 'runs what it builds'),
      ('cargo bench', 'runs what it builds'),
      ('cargo nextest run', 'nextest'),
      ('cargo +nightly test', 'toolchain'),
      ('/opt/custom/bin/cargo test', 'particular tool'),
      ('./cargo check', 'particular tool'),
      (r'D:\sdk\cargo.exe test', 'particular tool'),
      ('cargo test --target x86_64-pc-windows-msvc', 'for Windows'),
      ('cargo test --features fl_engine/windows-skia', 'Windows only'),
      ('cargo test --all-features', 'windows-skia'),
      ('cargo test --test win', 'Windows only'),
      ('cargo test --config x=1', 'not an option'),
      ('cargo test -- C:/dump', 'outside the snapshot'),
      ('cargo test -- --out=../dump', 'outside the snapshot'),
    ]) {
      expect(cargo(c.$1).here, contains(c.$2), reason: c.$1);
    }
    expect(
      cargo(
        'cargo test',
        env: <String, String>{'FL_BLESS': '1', 'RUSTFLAGS': '-g'},
      ).here,
      contains('FL_BLESS, RUSTFLAGS'),
    );
    expect(
      cargo(
        'cargo test',
        env: <String, String>{'CARGO_HOME': 'x', 'PATH': 'y', 'FL_BLESS': ''},
      ).here,
      isNull,
    );
  });

  test('every request of a command that may go is one the worker takes', () {
    final HeavyGuestCommand c = cargo('cargo test -p fl_engine a::b');
    final SchedGuestWork w = SchedGuestWork(
      repo: kHeavyGuestRepos.first.id,
      dir: '',
      verb: c.verb,
      args: c.args,
    );
    expect(w.request('a' * 40), <String>[
      'fushi-layout',
      'a' * 40,
      '.',
      'conformance/fonts/fetch_fonts.mjs',
      'test',
      '--package=fl_engine',
      'a::b',
    ]);
    final SchedGuestWork back =
        SchedWork.fromJson(w.toJson()) as SchedGuestWork;
    expect(back.toJson(), w.toJson());
    expect(() => w.request('main'), throwsFormatException);
  });

  test(
    'portable commands stay inside a registered checkout with their own toolchain',
    () {
      String makeGuest(String id) {
        final String root = slash('${tmp.path}/$id');
        put('$root/.git/HEAD', '');
        for (final String m in heavyGuestRepo(id)!.markers) {
          put('$root/$m', '');
        }
        return root;
      }

      final String asr = makeGuest('fushi-subtitles');
      final String web = makeGuest('fushi-moe');
      final String pkg = '$asr/packages/asr_subtitles';
      HeavyGuestCommand plan(
        List<String> args, {
        Map<String, String> env = const <String, String>{},
      }) => heavyGuestCommand(args, target(args, cwd: pkg)!, environment: env);
      final List<String> tests = <String>[
        'dart',
        'test',
        'test/sentence_test.dart',
      ];
      expect(target(tests, cwd: pkg)!.dir, 'packages/asr_subtitles');
      expect(plan(tests).here, isNull);
      expect(plan(tests).runsTests, isTrue);
      expect(
        plan(tests, env: const <String, String>{'ASR_MODEL': 'here'}).here,
        isNotNull,
      );
      expect(
        plan(<String>['dart', 'analyze', '--fatal-infos', 'lib']).here,
        isNull,
      );
      for (final String arg in <String>[
        '../x',
        '/x',
        r'C:\secret',
        '--coverage=out',
        '--platform=chrome',
        '--define=KEY=x',
        'x\ny',
      ]) {
        expect(
          plan(<String>['dart', 'test', arg]).here,
          isNotNull,
          reason: arg,
        );
      }
      expect(plan(<String>['/opt/bin/dart', 'test']).here, isNotNull);
      expect(target(<String>['dart', 'run', 'foo'], cwd: pkg), isNull);
      expect(target(<String>['dart', 'test'], cwd: web), isNull);
      expect(target(<String>['cargo', 'test'], cwd: pkg), isNull);
      final List<String> verify = <String>['npm', 'run', 'verify'];
      expect(target(verify, cwd: '$web/edge'), isNull);
      expect(target(<String>[...verify, '--', 'unsafe'], cwd: web), isNull);
      expect(target(<String>['npm', 'run', 'deploy'], cwd: web), isNull);
      final HeavyGuestCommand npm = heavyGuestCommand(
        verify,
        target(verify, cwd: web)!,
        environment: const <String, String>{},
      );
      expect((npm.verb, npm.runsTests, npm.here), ('npm-verify', true, null));
      expect(npm.args, isEmpty);
      put('$pkg/nested/.git/HEAD', '');
      expect(target(tests, cwd: '$pkg/nested'), isNull);
    },
  );

  test(
    'guest wire and delegate respect repository, generation, arguments and tool capabilities',
    () {
      SchedGuestWork work(
        String repo,
        String verb, [
        List<String> args = const <String>[],
      ]) => SchedGuestWork(repo: repo, dir: '', verb: verb, args: args);
      final SchedGuestWork rust = work('fushi-layout', 'check');
      final SchedGuestWork dart = work('fushi-subtitles', 'dart-test');
      final SchedGuestWork npm = work('fushi-moe', 'npm-verify');
      expect(schedDelegateKnows(77, SchedJobKind.guest, rust), isFalse);
      expect(schedDelegateKnows(78, SchedJobKind.guest, rust), isTrue);
      for (final SchedGuestWork w in <SchedGuestWork>[dart, npm]) {
        expect(schedDelegateKnows(79, SchedJobKind.guest, w), isFalse);
        expect(schedDelegateKnows(80, SchedJobKind.guest, w), isTrue);
        expect(schedDelegateKnows(null, SchedJobKind.guest, w), isFalse);
        expect(w.request('a' * 40).last, w.verb);
        expect(SchedWork.fromJson(w.toJson()).toJson(), w.toJson());
      }
      expect(schedWorkNeeds(dart), isEmpty);
      expect(schedWorkNeeds(npm), <String>{'node'});
      for (final SchedGuestWork w in <SchedGuestWork>[
        work('other', 'test'),
        work('fushi-layout', 'dart-test'),
        work('fushi-moe', 'npm-run'),
        work('fushi-subtitles', 'dart-analyze', <String>['../../x']),
        work('fushi-moe', 'npm-verify', <String>['deploy']),
      ]) {
        expect(() => w.request('a' * 40), throwsFormatException);
      }
    },
  );

  group('how long it takes here', () {
    ({HeavyGuestHeat heat, int ms}) estimate(
      String command, [
      List<HeavyGuestRun> runs = const <HeavyGuestRun>[],
    ]) {
      final List<String> words = command.split(' ');
      return heavyGuestEstimate(
        target(words)!,
        cargo(command),
        command: words,
        environment: const <String, String>{},
        cwd: repo,
        runs: runs,
      );
    }

    const String probe = 'cargo test -p fl_engine --test probe case_a';

    /// As cargo leaves it: the test was up to date at [at].
    void built(DateTime at) {
      final String d = '$repo/target/debug/.fingerprint/fl_engine-0a1b';
      put('$d/test-integration-test-probe', '');
      put('$d/invoked.timestamp', '');
      File('$d/invoked.timestamp').setLastModifiedSync(at);
    }

    test('a filtered test that compiles the world is worth sending; the same '
        'one built already is not', () {
      expect(estimate(probe).heat, HeavyGuestHeat.cold);
      expect(estimate(probe).ms, greaterThan(kHeavyGuestHotMs));
      built(DateTime.now().add(const Duration(minutes: 1)));
      expect(estimate(probe).heat, HeavyGuestHeat.built);
      expect(estimate(probe).ms, lessThanOrEqualTo(kHeavyGuestHotMs));
      // A new probe of the same crate: its dependencies are compiled.
      expect(
        estimate('cargo test -p fl_engine --test other').heat,
        HeavyGuestHeat.changed,
      );
      put('$repo/crates/fl_engine/tests/other.rs', '');
      expect(estimate('cargo test --test other').heat, HeavyGuestHeat.changed);
      expect(
        estimate('cargo test -p fl_tree --test other').heat,
        HeavyGuestHeat.cold,
      );
    });

    test('changed sources, and what such runs took here', () {
      built(DateTime.now().subtract(const Duration(hours: 1)));
      expect(estimate(probe).heat, HeavyGuestHeat.changed);
      HeavyGuestRun run(int ms, String build) => (
        atMs: 0,
        repo: 'fushi-layout',
        root: '/elsewhere',
        build: build,
        filtered: true,
        heat: HeavyGuestHeat.changed,
        ms: ms,
      );
      final String key = heavyGuestBuildKey(
        target(probe.split(' '))!,
        cargo(probe),
      );
      expect(
        estimate(probe, <HeavyGuestRun>[
          run(200000, key),
          run(240000, key),
          run(260000, key),
          run(1, 'test --package=other'),
        ]).ms,
        240000,
      );
    });

    test('a whole workspace goes by the runs on record', () {
      const String all = 'cargo test --workspace';
      expect(estimate(all).heat, HeavyGuestHeat.cold);
      final Directory state = Directory('${tmp.path}/state');
      appendHeavyGuestRun(state, (
        atMs: DateTime.now()
            .add(const Duration(minutes: 1))
            .millisecondsSinceEpoch,
        repo: 'fushi-layout',
        root: repo,
        build: heavyGuestBuildKey(target(all.split(' '))!, cargo(all)),
        filtered: false,
        heat: HeavyGuestHeat.cold,
        ms: 300000,
      ));
      final List<HeavyGuestRun> runs = readHeavyGuestRuns(state);
      // Its target/ is gone: cold again.
      expect(estimate(all, runs).heat, HeavyGuestHeat.cold);
      Directory('$repo/target').createSync();
      expect(estimate(all, runs).heat, HeavyGuestHeat.built);
    });
  });

  group('the snapshot', () {
    setUp(() {
      Directory('$repo/.git').deleteSync();
      // Match the real layout project: only downloaded fonts are ignored,
      // not conformance/fonts/fetch_fonts.mjs, which is a required marker.
      put('$repo/.gitignore', 'target/\n/conformance/fonts/files/\n');
      git(<String>['init', '--quiet']);
      git(<String>['add', '.']);
      git(<String>['commit', '--quiet', '-m', 'one']);
    });

    /// Every file below [dir] with what is in it (git renews the time of an
    /// object it finds there already).
    Map<String, String> files(String dir) => <String, String>{
      for (final FileSystemEntity e in Directory(dir).listSync(recursive: true))
        if (e is File) e.path: base64.encode(e.readAsBytesSync()),
    };

    test(
      'credential files or missing registration markers prevent the whole upload',
      () async {
        final Directory state = Directory('${tmp.path}/state');
        final List<String> messages = <String>[];
        Future<SchedJobSource?> source() =>
            heavyGuestSource(repo, kHeavyGuestRepos.first, state, messages.add);
        put('$repo/.env.example', 'PUBLIC_NAME=\n');
        expect(await source(), isNotNull, reason: messages.join('\n'));
        put('$repo/local/.env.production', 'SYNTHETIC=not-a-real-value');
        git(<String>['add', '--force', '--', 'local/.env.production']);
        expect(await source(), isNull);
        expect(messages.last, contains('withheld'));
        expect(messages.last, isNot(contains('.env.production')));
        File('$repo/local/.env.production').deleteSync();
        File('$repo/${kHeavyGuestRepos.first.markers.first}').deleteSync();
        expect(await source(), isNull);
        for (final String name in <String>[
          '.npmrc',
          'dir/KEY.PEM',
          'local.properties',
          'signing.keystore',
          'id_rsa',
          'secrets.local.json',
        ]) {
          expect(heavyGuestPrivatePath(name), isTrue, reason: name);
        }
      },
    );

    test('has the untracked probe and the edits of the worktree it is of, not '
        'what is ignored, and leaves that repository alone', () async {
      final String wt = slash('${tmp.path}/wt');
      git(<String>['worktree', 'add', '--quiet', '-b', 'b', wt]);
      put('$wt/crates/a/tests/probe.rs', '#[test] fn p() {}\n');
      put('$wt/Cargo.toml', '[workspace]\n# edited\n');
      put('$wt/target/x', 'x');
      put('$wt/conformance/fonts/files/a.ttf', 'x');
      final Map<String, String> before = files('$repo/.git');
      final List<String> said = <String>[];
      final Directory state = Directory('${tmp.path}/state');
      final SchedJobSource s = (await heavyGuestSource(
        wt,
        kHeavyGuestRepos.first,
        state,
        said.add,
      ))!;
      expect(files('$repo/.git'), before);
      expect(s.snapshot.guest, isTrue);
      expect(SchedSnapshot.fromJson(s.snapshot.toJson()).guest, isTrue);
      expect(said.single, contains('HEAD + working tree'));
      // The store alone has all of it: it is what the push reads.
      String gitInStore(List<String> args) =>
          git(args, at: s.snapshot.repoRoot);
      final List<String> names = gitInStore(<String>[
        'ls-tree',
        '-r',
        '--name-only',
        s.snapshot.tree,
      ]).split('\n');
      expect(names, contains('crates/a/tests/probe.rs'));
      expect(names.where((String n) => n.startsWith('target')), isEmpty);
      expect(names, containsAll(kHeavyGuestRepos.first.markers));
      expect(
        names.where((String n) => n.startsWith('conformance/fonts/files/')),
        isEmpty,
      );
      expect(
        gitInStore(<String>['show', '${s.snapshot.commit}:Cargo.toml']),
        contains('# edited'),
      );
      // One lock file, one key: whatever else changed.
      final SchedJobSource main = (await heavyGuestSource(
        repo,
        kHeavyGuestRepos.first,
        state,
        said.add,
      ))!;
      expect(main.snapshot.tree, isNot(s.snapshot.tree));
      expect(main.prepareKey, s.prepareKey);
      expect(s.prepareKey, startsWith('guest:fushi-layout:'));
    });

    test('that git cannot make is said, and the run stays here', () async {
      File('$repo/.git/HEAD').writeAsStringSync('ref: refs/heads/none\n');
      final List<String> said = <String>[];
      expect(
        await heavyGuestSource(
          repo,
          kHeavyGuestRepos.first,
          Directory('${tmp.path}/state'),
          said.add,
        ),
        isNull,
      );
      expect(said.single, contains('this machine only'));
    });
  });

  // 2026-12-25: PowerShell said in GBK that the script is not there, and the
  // strict UTF-8 reader ended heavy.dart with exit 255.
  test(
    'a checkout without the native library script is refused in words',
    () async {
      final HostNativeLibsResult r = await ensureHostNativeLibs(repoRoot: repo);
      expect(r.ok, isFalse);
      expect(r.message, contains('not a checkout of this repository'));
    },
  );
}
