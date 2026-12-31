// tests-for-changes: .github/workflows/release.yml tool/release_shard_sign.mjs
// 主人电脑那一侧的发包分片（fushi/tool/test_flow/release_assist.dart，docs/agent/ci.md
// 「发包全量的签名分片」）：什么时候才领、领了怎样才算绿、哪些不签。验签的反例在
// tool/release_shard_sign.test.mjs。钥匙都是现场生成的临时钥匙。
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_auto_gate.dart';
import '../../tool/sched/sched_cloud_box.dart'
    show CloudLeg, cloudAskBranch, cloudBoxBranches, cloudBranch, cloudHasDesk;
import '../../tool/sched/sched_remote_cloud.dart'
    show
        SchedCloudSigned,
        schedCloudAssistNodeNames,
        schedCloudSigned,
        schedCloudSignedNow;
import '../../tool/test_flow/release_assist.dart';
import '../../tool/test_flow/unit_status.dart';
import '../helpers/sdk_dart_executable.dart';

const String _repo = 'o/n';
const String _signer = '../tool/release_shard_sign.mjs';
final String _sha = 'ab' * 20;

/// GitHub's answers by a piece of the path; anything else fails.
ReleaseGh _gh(Map<String, Object?> answers) => (List<String> args) async {
  for (final MapEntry<String, Object?> e in answers.entries) {
    if (args[1].contains(e.key)) {
      return ProcessResult(0, 0, jsonEncode(e.value), '');
    }
  }
  return ProcessResult(0, 1, '', 'HTTP 502');
};

Map<String, Object?> _answers({
  String status = 'in_progress',
  List<Object?> jobs = const <Object?>[],
  String event = 'push',
  String branch = 'develop',
}) {
  final Map<String, Object?> run = <String, Object?>{
    'id': 7,
    'head_sha': _sha,
    'event': event,
    'head_branch': branch,
    'status': status,
  };
  return <String, Object?>{
    'runs/7/jobs': <String, Object?>{'jobs': jobs},
    'runs/7': run,
    'release.yml/runs': <String, Object?>{
      'workflow_runs': <Object?>[run],
    },
  };
}

Map<String, String> _job(String name, String status) => <String, String>{
  'name': name,
  'status': status,
};

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('release_assist'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<ReleaseRun?> find(Map<String, Object?> answers) =>
      waitingReleaseRun(_repo, 'develop', gh: _gh(answers));

  group('只领分片还没定下来的那一轮', () {
    test('还在排队，或者定矩阵的那个 job 还没开始：领', () async {
      expect(await find(_answers(status: 'pending')), (id: 7, sha: _sha));
      expect(await find(_answers(status: 'queued')), isNotNull);
      expect(
        await find(
          _answers(
            jobs: <Object?>[
              _job('host-test-libs', 'in_progress'),
              _job(kReleasePickJob, 'queued'),
            ],
          ),
        ),
        isNotNull,
      );
    });

    test('矩阵在定或已定、整轮结束、不是 develop 的 push、读不到：不领', () async {
      for (final Map<String, Object?> answers in <Map<String, Object?>>[
        _answers(jobs: <Object?>[_job(kReleasePickJob, 'in_progress')]),
        _answers(jobs: <Object?>[_job(kReleasePickJob, 'completed')]),
        _answers(jobs: <Object?>[_job('build', 'queued')]),
        _answers(),
        _answers(status: 'completed'),
        _answers(status: 'pending', event: 'release'),
        _answers(status: 'pending', branch: 'main'),
        _answers(status: 'pending')..remove('runs/7/jobs'),
        _answers(status: 'pending')..remove('runs/7'),
        <String, Object?>{},
        <String, Object?>{
          'release.yml/runs': <String, Object?>{'workflow_runs': <Object?>[]},
        },
      ]) {
        expect(await find(answers), isNull, reason: jsonEncode(answers));
      }
    });

    test('「不知道」与「晚了」分得开：跑着的只为后者停', () async {
      final ReleaseRun run = (id: 7, sha: _sha);
      Future<bool?> waits(Map<String, Object?> a) =>
          releaseRunWaits(_repo, run, gh: _gh(a));
      expect(await waits(<String, Object?>{}), isNull);
      expect(await waits(_answers(status: 'completed')), isFalse);
      expect(
        await waits(
          _answers(jobs: <Object?>[_job(kReleasePickJob, 'completed')]),
        ),
        isFalse,
      );
    });

    test('release.yml 里真有这个 job，片数从它的验签命令读', () {
      final String workflow = File(
        '../.github/workflows/release.yml',
      ).readAsStringSync();
      expect(workflow, contains('\n  $kReleasePickJob:\n'));
      expect(releaseShardCount(workflow), greaterThan(1));
      expect(releaseShardCount('name: x'), isNull);
    });
  });

  group('发包能信谁的日志', () {
    late String workers;
    void write(String name, Object? json) => File(
      '${tmp.path}/$name',
    ).writeAsStringSync(json is String ? json : jsonEncode(json));
    Map<String, Object?> worker(String name, String kind, String os) =>
        <String, Object?>{
          'name': name,
          'kind': kind,
          'os': os,
          if (kind != 'local') 'host': 'u@h',
        };
    void machines(List<Map<String, Object?>> list) =>
        write('workers.json', <String, Object?>{'workers': list});
    void claude(Map<String, Object?> more) =>
        write('cloud.local.json', <String, Object?>{
          'machines': 2,
          'box': 'https://github.com/me/ci-box.git',
          'boxIsMachinesOnly': true,
          'fireUrl':
              'https://api.anthropic.com/v1/claude_code/routines/trig_1/fire',
          'tokenFile': '${tmp.path}/token',
          ...more,
        });
    void codex([Map<String, Object?> more = const <String, Object?>{}]) =>
        write('codex.local.json', <String, Object?>{
          'machines': 1,
          'box': 'https://github.com/me/codex.git',
          'env': 'WORKSPACE~asenvcfg_EXAMPLE',
          'boxIsMachinesOnly': true,
          ...more,
        });
    const Set<String> cloud = <String>{'cloud-1', 'cloud-2'};

    setUp(() {
      workers = '${tmp.path}/workers.json';
      write('token', 'x');
      machines(<Map<String, Object?>>[
        worker('self-win', 'local', 'windows'),
        worker('self-mac', 'ssh-trusted', 'macos'),
        worker('friend', 'ssh-shim', 'linux'),
      ]);
    });

    test('写明了信箱只有云机写、又没与会话合用：云机收', () {
      claude(<String, Object?>{});
      expect(releaseNodes(workers), cloud);
      expect(schedCloudSigned(workers).refused, isNull);
      claude(<String, Object?>{
        'sessionBox': 'https://github.com/me/sessions.git',
      });
      expect(releaseNodes(workers), cloud);
    });

    test('没写明就不收，不管有没有填 sessionBox；两家一样，原因点名缺哪一项', () {
      for (final Object? said in <Object?>[null, false]) {
        for (final String? sessions in <String?>[
          null,
          'https://github.com/me/sessions.git',
        ]) {
          claude(<String, Object?>{
            'boxIsMachinesOnly': ?said,
            'sessionBox': ?sessions,
          });
          // `?` 只是不覆盖默认值：真要去掉这一项得重写整份。
          if (said == null) {
            final File f = File('${tmp.path}/cloud.local.json');
            f.writeAsStringSync(
              f.readAsStringSync().replaceFirst(
                '"boxIsMachinesOnly":true,',
                '',
              ),
            );
          }
          expect(releaseNodes(workers), isEmpty, reason: '$said $sessions');
          expect(
            schedCloudSigned(workers).refused,
            allOf(
              contains('cloud-1, cloud-2'),
              contains('"boxIsMachinesOnly": true'),
              contains('cloud.local.json'),
            ),
          );
          expect(schedCloudAssistNodeNames(workers), cloud);
        }
      }
      claude(<String, Object?>{});
      codex(<String, Object?>{'boxIsMachinesOnly': false});
      expect(releaseNodes(workers), cloud);
      expect(
        schedCloudSigned(workers).refused,
        allOf(
          contains('codex-1'),
          contains('"boxIsMachinesOnly": true'),
          contains('codex.local.json'),
          isNot(contains('cloud-1')),
        ),
      );
    });

    test('同一个信箱，换什么写法都不收；PR 快门照旧认', () {
      for (final String same in <String>[
        'https://github.com/me/ci-box.git',
        'https://github.com/Me/CI-Box',
        'git@github.com:me/ci-box.git',
        'ssh://git@github.com/me/ci-box/',
        'http://local_proxy@127.0.0.1:41235/git/me/ci-box',
      ]) {
        claude(<String, Object?>{'sessionBox': same});
        expect(releaseNodes(workers), isEmpty, reason: same);
        expect(
          schedCloudSigned(workers).refused,
          allOf(contains('cloud-1, cloud-2'), contains('sessionBox')),
        );
        expect(schedCloudAssistNodeNames(workers), cloud);
      }
    });

    test('写明会话能写也算（signWithSessions）：合用信箱的云机照收，各家各写各的', () {
      const String box = 'https://github.com/me/ci-box.git';
      for (final bool? only in <bool?>[null, false, true]) {
        claude(<String, Object?>{
          'sessionBox': box,
          'signWithSessions': true,
          'boxIsMachinesOnly': ?only,
        });
        expect(releaseNodes(workers), cloud, reason: '$only');
        expect(schedCloudSigned(workers).refused, isNull);
      }
      // 只写在 Claude 那份里，不替 Codex 担保；写在 Codex 那份里也一样。
      codex(<String, Object?>{'boxIsMachinesOnly': false});
      expect(releaseNodes(workers), cloud);
      codex(<String, Object?>{
        'boxIsMachinesOnly': false,
        'signWithSessions': true,
      });
      claude(<String, Object?>{'sessionBox': box, 'signWithSessions': false});
      expect(releaseNodes(workers), <String>{'codex-1'});
      // 关了 countForCi 的池不因此算数。
      claude(<String, Object?>{'countForCi': false, 'signWithSessions': true});
      expect(releaseNodes(workers), <String>{'codex-1'});
      // 会话自己的配置（有位置名）从不签名。
      claude(<String, Object?>{
        'desk': 'd20261231x0a1b2c3d',
        'signWithSessions': true,
      });
      expect(releaseNodes(workers), <String>{'codex-1'});
      // 写错类型：整份不可用，谁都不收。
      claude(<String, Object?>{'signWithSessions': 'yes'});
      expect(releaseNodes(workers), isEmpty);
      expect(schedCloudSigned(workers).refused, contains('cannot be used'));
    });

    test('每家的池各自判', () {
      codex();
      claude(<String, Object?>{'sessionBox': 'git@github.com:me/ci-box'});
      expect(releaseNodes(workers), <String>{'codex-1'});
      claude(<String, Object?>{'sessionBox': 'git@github.com:me/codex'});
      expect(releaseNodes(workers), cloud);
      claude(<String, Object?>{'countForCi': false});
      expect(releaseNodes(workers), <String>{'codex-1'});
    });

    test('配置读不出来：当作不可信，别家的云机也不收', () {
      codex();
      for (final String broken in <String>['{', '[]', '{"machines": 0}']) {
        write('cloud.local.json', broken);
        expect(releaseNodes(workers), isEmpty, reason: broken);
        expect(schedCloudSigned(workers).refused, contains('cannot be used'));
      }
      claude(<String, Object?>{'sessionBox': ''});
      expect(releaseNodes(workers), isEmpty);
      claude(<String, Object?>{});
      write('workers.json', '{');
      expect(releaseNodes(workers), isEmpty);
      expect(releaseNodes('${tmp.path}/none.json'), isEmpty);
      expect(releaseNodes(null), isEmpty);
    });

    test('合用信箱时只剩主人自己的 Linux 机器', () {
      machines(<Map<String, Object?>>[
        worker('self-win', 'local', 'windows'),
        worker('self-linux', 'ssh-trusted', 'linux'),
        worker('friend', 'ssh-shim', 'linux'),
      ]);
      claude(<String, Object?>{'sessionBox': 'git@github.com:me/ci-box'});
      expect(releaseNodes(workers), <String>{'self-linux'});
    });

    test('调度器的日志和状态里写明云机结果不签，只记一次；改好就不再说', () async {
      claude(<String, Object?>{'sessionBox': 'git@github.com:me/ci-box'});
      final List<String> logs = <String>[];
      final SchedAutoGate g = SchedAutoGate(
        logDir: Directory('${tmp.path}/logs'),
        idleCapacity: () => false,
        log: logs.add,
        list: (AutoGateConfig _) async => '[]',
        allowlist: (AutoGateConfig _) async => <String>[],
        commonDir: (String _) => '${tmp.path}/common',
      );
      AutoGateConfig config({bool assistOnly = true}) => AutoGateConfig(
        checkout: tmp.path,
        assistOnly: assistOnly,
        workersConfig: workers,
      );
      const String said = 'cloud results are not signed for releases';
      g.configure(config());
      await g.debugPoll();
      await g.debugPoll();
      expect(logs.where((String l) => l.contains(said)), hasLength(1));
      expect(g.statusLines().join(), contains(said));
      // cloud.local.json 改了，workers 配置没变：下一次轮询就跟上。
      claude(<String, Object?>{});
      await g.debugPoll();
      expect(g.statusLines().join(), isNot(contains(said)));
      claude(<String, Object?>{'sessionBox': 'git@github.com:me/ci-box'});
      await g.debugPoll();
      expect(logs.where((String l) => l.contains(said)), hasLength(2));
      // 不代跑的一侧本来就不签，不提。
      g.configure(config(assistOnly: false));
      expect(g.statusLines().join(), isNot(contains(said)));
    });

    group('写明了还要看信箱里有没有会话的分支', () {
      const String desk = 'd20261231x0a1b2c3d';
      late String box;

      void git(List<String> args) {
        final ProcessResult r = Process.runSync('git', <String>[
          '-c',
          'user.name=t',
          '-c',
          'user.email=t@example.invalid',
          '-c',
          'commit.gpgsign=false',
          ...args,
        ], workingDirectory: box);
        expect(r.exitCode, 0, reason: '${r.stderr}');
      }

      void branch(String name) => git(<String>['branch', '-f', name, 'main']);

      setUp(() {
        box = (Directory('${tmp.path}/box')..createSync()).path;
        git(<String>['init', '-q', '-b', 'main']);
        git(<String>['commit', '-q', '--allow-empty', '-m', 'x']);
        branch(cloudBranch(1, CloudLeg.inbox));
        branch(cloudBranch(1, CloudLeg.outbox));
      });

      test('云机和开发机自己的分支不算，会话的任何一条都算', () async {
        claude(<String, Object?>{'box': box});
        expect((await schedCloudSignedNow(workers)).nodes, cloud);
        expect((await schedCloudSignedNow(workers)).refused, isNull);
        for (final String b in <String>[
          cloudBranch(1, CloudLeg.inbox, desk: desk),
          cloudAskBranch(desk),
          'claude/$desk',
        ]) {
          branch(b);
          final SchedCloudSigned now = await releaseNodesNow(workers);
          expect(now.nodes, isEmpty, reason: b);
          expect(
            now.refused,
            allOf(contains('cloud-1, cloud-2'), contains('session')),
          );
          git(<String>['branch', '-D', b]);
          expect((await releaseNodesNow(workers)).nodes, cloud);
        }
        expect(cloudHasDesk(<String>['x$desk', 'claude/d1x2-in']), isFalse);
      });

      test('写明会话能写也算的：有会话分支照收，也不去查', () async {
        claude(<String, Object?>{
          'box': box,
          'sessionBox': box,
          'boxIsMachinesOnly': false,
          'signWithSessions': true,
        });
        branch(cloudBranch(1, CloudLeg.inbox, desk: desk));
        final SchedCloudSigned now = await releaseNodesNow(workers);
        expect(now.nodes, cloud);
        expect(now.refused, isNull);
        await schedCloudSignedNow(
          workers,
          branches: (String b) async => fail('looked at $b'),
        );
      });

      test('查不了信箱：不收，别家的池照旧', () async {
        claude(<String, Object?>{'box': '${tmp.path}/none'});
        codex();
        final SchedCloudSigned now = await schedCloudSignedNow(
          workers,
          branches: (String b) async => b.contains('codex')
              ? <String>['main']
              : await cloudBoxBranches(b),
        );
        expect(now.nodes, <String>{'codex-1'});
        expect(now.refused, contains('could not be looked at'));
      });

      test('没写明的不去查', () async {
        claude(<String, Object?>{'box': box, 'boxIsMachinesOnly': false});
        final SchedCloudSigned now = await schedCloudSignedNow(
          workers,
          branches: (String b) async => fail('looked at $b'),
        );
        expect(now.nodes, isEmpty);
        expect(now.refused, schedCloudSigned(workers).refused);
      });

      test('--assist-release 开头就查，写明原因，没有别的机器就退出 0', () async {
        claude(<String, Object?>{'box': box});
        branch(cloudAskBranch(desk));
        final Directory cwd = Directory('${tmp.path}/nowhere')..createSync();
        final ProcessResult r = await Process.run(
          sdkDartExecutable(),
          <String>[
            File('tool/local_gate.dart').absolute.path,
            '--assist-release',
          ],
          workingDirectory: cwd.path,
          environment: <String, String>{
            'FUSHI_DIST_CONFIG': workers,
            'GIT_CEILING_DIRECTORIES': tmp.path,
          },
        );
        expect(r.exitCode, 0, reason: '${r.stderr}');
        expect('${r.stdout}', contains('has branches of a session in it'));
        expect('${r.stdout}', contains('no machine'));
      });
    });

    test('一台能信的都没有：不取代码、不问 GitHub、不建工作区，直接退出 0', () async {
      claude(<String, Object?>{'sessionBox': 'git@github.com:me/ci-box'});
      // 不是 git 仓库：再往下走一步都会出错。
      final Directory cwd = Directory('${tmp.path}/nowhere')..createSync();
      final ProcessResult r = await Process.run(
        sdkDartExecutable(),
        <String>[
          File('tool/local_gate.dart').absolute.path,
          '--assist-release',
        ],
        workingDirectory: cwd.path,
        environment: <String, String>{
          'FUSHI_DIST_CONFIG': workers,
          'GIT_CEILING_DIRECTORIES': tmp.path,
        },
      );
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect('${r.stdout}'.trim().split('\n').last, contains('no machine'));
      expect('${r.stdout}', contains('cloud results are not signed'));
      expect(cwd.listSync(), isEmpty);
      expect(
        await autoGateReleaseWaiting(
          AutoGateConfig(checkout: cwd.path, workersConfig: workers),
        ),
        (sha: null, cloud: null),
      );
    });
  });

  group('签名', () {
    late Map<String, String> env;
    late String public;

    String node(List<String> args) {
      final ProcessResult r = Process.runSync('node', args, environment: env);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      return '${r.stdout}'.trim();
    }

    /// A throwaway key at [path]; returns its public line.
    String makeKey(String path) => node(<String>[
      '--input-type=module',
      '-e',
      "import {generateKeyPairSync} from 'node:crypto';"
          "import {writeFileSync} from 'node:fs';"
          'import {publicLine} from ${jsonEncode(File(_signer).absolute.uri.toString())};'
          "const {privateKey} = generateKeyPairSync('ed25519');"
          "writeFileSync(${jsonEncode(path)}, privateKey.export({type: 'pkcs8', format: 'pem'}), {mode: 0o600});"
          'console.log(publicLine(privateKey));',
    ]);

    setUp(() {
      env = <String, String>{
        'FUSHI_RELEASE_SHARD_KEY_FILE': '${tmp.path}/key.pem',
      };
      public = makeKey('${tmp.path}/key.pem');
    });

    test('没有公钥、不是本机那把、公钥读不懂、本机没有私钥：整套不启动', () async {
      final String root = '${tmp.path}/repo';
      void git(List<String> args) {
        final ProcessResult r = Process.runSync('git', <String>[
          '-c',
          'user.name=t',
          '-c',
          'user.email=t@example.invalid',
          '-c',
          'commit.gpgsign=false',
          ...args,
        ], workingDirectory: root);
        expect(r.exitCode, 0, reason: '${r.stderr}');
      }

      Directory(root).createSync();
      git(<String>['init', '-q']);
      git(<String>['commit', '-q', '--allow-empty', '-m', 'none']);
      Future<bool> on([Map<String, String>? other]) => releaseSigningOn(
        root,
        'HEAD',
        signer: File(_signer).absolute.path,
        environment: other ?? env,
      );
      expect(await on(), isFalse);
      Future<bool> withKey(String line, [Map<String, String>? other]) {
        File('$root/$kReleaseKeyPath')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('$line\n');
        git(<String>['add', kReleaseKeyPath]);
        git(<String>['commit', '-q', '-m', 'key']);
        return on(other);
      }

      expect(await withKey(makeKey('${tmp.path}/other.pem')), isFalse);
      expect(await withKey('ed25519 nonsense'), isFalse);
      expect(await withKey(public), isTrue);
      expect(
        await on(<String, String>{
          'FUSHI_RELEASE_SHARD_KEY_FILE': '${tmp.path}/gone.pem',
        }),
        isFalse,
      );
      // 只在工作区里改的公钥不算，认的是 develop 那个提交。
      File('$root/$kReleaseKeyPath').deleteSync();
      expect(await on(), isTrue);
    });

    test('日志核对过的绿片签得出、验得过；别的提交、少一个 suite 的不签', () async {
      final Directory out = Directory('${tmp.path}/dist')..createSync();
      const List<List<String>> shards = <List<String>>[
        <String>['test/a_test.dart'],
        <String>['test/b_test.dart', 'test/c_test.dart'],
      ];
      void write(
        List<String> suites, {
        String? commit,
        String node = 'cloud-1',
      }) {
        File('${out.path}/run.log').writeAsStringSync(
          'snapshot ${(commit ?? _sha).substring(0, 12)} (= HEAD); held at '
          'HEAD: \n',
        );
        File('${out.path}/batches.jsonl').writeAsStringSync(
          '${jsonEncode(<String, Object?>{'batch': 1, 'node': node, 'purpose': 'first', 'paths': suites, 'exitCode': 0, 'outcome': 'ok'})}\n',
        );
        File('${out.path}/batch-1.$node.jsonl').writeAsStringSync(
          <Object?>[
            <String, Object?>{'type': 'start'},
            for (final (int i, String s) in suites.indexed) ...<Object?>[
              <String, Object?>{
                'type': 'suite',
                'suite': <String, Object?>{'id': i, 'path': '/w/fushi/$s'},
              },
              <String, Object?>{
                'type': 'testStart',
                'test': <String, Object?>{'id': i, 'suiteID': i, 'name': 't'},
              },
              <String, Object?>{
                'type': 'testDone',
                'testID': i,
                'result': 'success',
                'skipped': false,
                'hidden': false,
              },
            ],
            <String, Object?>{'type': 'done', 'success': true},
          ].map(jsonEncode).join('\n'),
        );
      }

      File file(String name, Object? json) =>
          File('${tmp.path}/$name')..writeAsStringSync(jsonEncode(json));
      final File partition = file('p.json', <String, Object?>{
        'shards': shards,
      });
      final File timings = file('t.json', <String, Object?>{
        'suites': <String, int>{'test/a_test.dart': 1},
      });
      final File pub = File('${tmp.path}/key.pub')..writeAsStringSync(public);
      Future<(Map<String, Object?>?, String)> told(SchedCloudSigned now) =>
          releaseEvidence(
            out,
            sha: _sha,
            exitCode: 0,
            nodes: const <String>{'cloud-1', 'self-linux'},
            now: () async => now,
            skippedByHosted: const <String, Set<String>>{},
          );
      Future<ProcessResult> sign() async {
        final (Map<String, Object?>? evidence, String why) = await told((
          nodes: const <String>{'cloud-1'},
          refused: null,
        ));
        expect(why, isEmpty);
        final File evidenceFile = file('e.json', evidence);
        return Process.runSync('node', <String>[
          _signer,
          'sign',
          '--repo=$_repo',
          '--commit=$_sha',
          '--shard=1/2',
          '--table=42',
          '--partition=${partition.path}',
          '--timings=${timings.path}',
          '--evidence=${evidenceFile.path}',
          '--public-key=${pub.path}',
        ], environment: env);
      }

      write(shards[1]);
      final ProcessResult signed = await sign();
      expect(signed.exitCode, 0, reason: '${signed.stderr}');
      final Map<String, dynamic> status =
          jsonDecode('${signed.stdout}') as Map<String, dynamic>;
      expect(
        signedShards(
          <CommitStatus>[
            CommitStatus(
              id: 1,
              context: status['context'] as String,
              state: 'success',
              description: status['description'] as String,
            ),
          ],
          2,
          '42',
        ),
        <int>{1},
      );
      final File ask = file('ask.json', <Object?>[
        <String, Object?>{...status, 'state': 'success'},
      ]);
      expect(
        node(<String>[
          '--input-type=module',
          '-e',
          "import {readFileSync} from 'node:fs';"
              'import {claimsIn, parsePublicKey, provenShards} from ${jsonEncode(File(_signer).absolute.uri.toString())};'
              'const read = (f) => readFileSync(f);'
              'console.log(JSON.stringify(provenShards({key: parsePublicKey(${jsonEncode(public)}),'
              "repo: 'o/n', commit: '$_sha', total: 2, shards: JSON.parse(read(${jsonEncode(partition.path)})).shards,"
              'timings: read(${jsonEncode(timings.path)}), claims: claimsIn(JSON.parse(read(${jsonEncode(ask.path)})), 2)})));',
        ]),
        '[1]',
      );

      write(shards[1], commit: 'cd' * 20);
      expect((await sign()).exitCode, isNot(0));
      write(<String>['test/b_test.dart']);
      expect((await sign()).exitCode, isNot(0));
      write(<String>[...shards[1], ...shards[0]]);
      expect((await sign()).exitCode, isNot(0));

      // 跑的时候会话进了信箱：云机跑的不签，主人自己的机器跑的照签。
      const SchedCloudSigned came = (
        nodes: <String>{'self-linux'},
        refused: 'a session came',
      );
      write(shards[1]);
      final (Map<String, Object?>? none, String why) = await told(came);
      expect(none, isNull);
      expect(why, contains('a session came'));
      write(shards[1], node: 'self-linux');
      expect((await told(came)).$1, containsPair('commit', _sha));
    });
  });

  test('改过的工作区、没有记下快照：不算跑的是这个提交', () {
    final File log = File('${tmp.path}/run.log');
    expect(ranCommit(tmp, _sha), isFalse);
    final String own = 'snapshot ${_sha.substring(0, 12)}';
    for (final (String text, bool ok) in <(String, bool)>[
      ('$own (= HEAD); held at HEAD: \n', true),
      ('$own (HEAD + working tree); held at HEAD: \n', false),
      ('snapshot 0123456789ab (= HEAD); held at HEAD: \n', false),
      ('$own (= HEAD); x\nsnapshot 0123456789ab (= HEAD); x\n', false),
      ('no snapshot of the working tree: this machine only\n', false),
    ]) {
      log.writeAsStringSync(text);
      expect(ranCommit(tmp, _sha), ok, reason: text);
    }
  });

  group('领取', () {
    test('从大到小，不同时跑同一片；红的、没证明的不签，别的照跑', () async {
      final List<int> asked = <int>[];
      final List<int> posted = <int>[];
      final ({List<int> signed, Map<int, String> not}) r =
          await signReleaseShards(
            left: <int>{0, 1, 2, 3},
            width: 2,
            waits: () async => true,
            run: (int i) async {
              asked.add(i);
              return i == 2
                  ? (null, 'red')
                  : (<String, Object?>{'shard': i}, '');
            },
            sign: (int i, Map<String, Object?> evidence) async {
              expect(evidence['shard'], i);
              posted.add(i);
              return i == 0 ? 'refused' : null;
            },
          );
      expect(asked, <int>[3, 2, 1, 0]);
      expect(posted..sort(), <int>[0, 1, 3]);
      expect(r.signed, <int>[1, 3]);
      expect(r.not, <int, String>{2: 'red', 0: 'refused'});
    });

    test('GitHub 已经定了矩阵，或者读不到：不再开新的', () async {
      for (final bool? answer in <bool?>[false, null]) {
        int asked = 0;
        final ({List<int> signed, Map<int, String> not}) r =
            await signReleaseShards(
              left: <int>{0, 1, 2},
              width: 1,
              waits: () async => asked == 0 ? true : answer,
              run: (int i) async {
                asked++;
                return (<String, Object?>{}, '');
              },
              sign: (_, _) async => null,
            );
        expect(asked, 1);
        expect(r.signed, <int>[2]);
      }
    });
  });
}
