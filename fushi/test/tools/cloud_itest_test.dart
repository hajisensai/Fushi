// What a cloud session may have run of the desktop integration tests on the
// owner's machine (tool/cloud_itest.dart): which files, which commit, and what
// it is told. The repositories are real ones; the bootstrap and dist_test are
// stood in for.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/cloud_handoff.dart' show handoffProcess, handoffRefusal;
import '../../tool/cloud_itest.dart';
import '../../tool/test_flow/dist_plan.dart';
import '../../tool/test_flow/dist_results.dart';

const String _listed = 'integration_test/listed_test.dart';
const String _probe = 'integration_test/probe_test.dart';
const String _brought = 'integration_test/brought_test.dart';
const String _id = '0123456789abcdef';

String _list(Iterable<String> files) => jsonEncode(<String, Object?>{
  'itests': <String, Object?>{
    for (final String f in files)
      f: <String, Object?>{
        'platforms': <String>['windows', 'macos'],
      },
  },
});

void main() {
  test('信箱里只收清单写法的文件名，别的一概不认', () {
    String? no(List<String> args) => handoffRefusal('itest', args);
    const String repo = 'hajisensai/Fushi';
    expect(no(<String>[repo, '7', _listed, _brought]), isNull);
    for (final List<String> bad in <List<String>>[
      <String>[],
      <String>[repo, '7'],
      <String>[repo, '0', _listed],
      <String>[repo, '7; x', _listed],
      <String>['hajisensai/fushi-layout', '7', _listed],
      <String>['else/Fushi', '7', _listed],
      <String>[repo, '7', _listed, _listed],
      <String>[repo, '7', '--build'],
      <String>[repo, '7', 'test/x_test.dart'],
      <String>[repo, '7', 'integration_test/x.dart'],
      <String>[repo, '7', 'integration_test/../lib/x_test.dart'],
      <String>[repo, '7', '/integration_test/x_test.dart'],
      <String>[repo, '7', r'integration_test\x_test.dart'],
      <String>[repo, '7', 'integration_test/x_test.dart\n'],
      <String>[repo, '7', r'integration_test/$(x)_test.dart'],
      <String>[
        repo,
        '7',
        for (int i = 0; i <= kCloudItestFiles; i++)
          'integration_test/n${i}_test.dart',
      ],
    ]) {
      expect(no(bad), isNotNull, reason: '$bad');
    }
  });

  test('清单以 develop 的为准；PR 自己加的只认 develop 上没有的新文件', () {
    String? no(
      String file, {
      List<String> head = const <String>[_listed, _probe, _brought],
      bool there = true,
    }) => cloudItestRefusal(
      <String>[file],
      develop: readDistItests(_list(<String>[_listed])),
      head: readDistItests(_list(head)),
      onHead: (_) => there,
      onDevelop: <String>{_listed, _probe}.contains,
    );
    expect(no(_listed), isNull);
    expect(no(_brought), isNull);
    expect(no(_probe), contains('on develop'));
    expect(no(_brought, head: <String>[_listed]), isNotNull);
    expect(no(_listed, head: <String>[_brought]), isNotNull);
    expect(no(_listed, there: false), isNotNull);
  });

  group('真的仓库', () {
    late Directory tmp;
    late String owner;
    late String session;
    late String develop;
    setUp(() {
      // As git names it (a Mac's temp directory is behind a link).
      tmp = Directory(
        Directory.systemTemp
            .createTempSync('cloud_itest_test')
            .resolveSymbolicLinksSync(),
      );
      owner = '${tmp.path}/owner';
      session = '${tmp.path}/session';
      _git(tmp.path, <String>['init', '--quiet', '--bare', 'origin.git']);
      _git(tmp.path, <String>['init', '--quiet', '-b', 'develop', 'session']);
      _git(session, <String>['remote', 'add', 'origin', '../origin.git']);
      File('$session/tool/git_fetch_commit.sh')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          File('../tool/git_fetch_commit.sh').readAsStringSync(),
        );
      _put(session, _listed, '1');
      _put(session, _probe, '1');
      _put(session, kDistItestManifestPath, _list(<String>[_listed]));
      develop = _push(session, 'develop');
      _git(tmp.path, <String>[
        'clone',
        '--quiet',
        '-b',
        'develop',
        'origin.git',
        'owner',
      ]);
      _git(session, <String>['checkout', '--quiet', '-b', 'claude/x']);
      _put(session, _listed, '2');
      _put(session, _brought, '2');
      _put(
        session,
        kDistItestManifestPath,
        _list(<String>[_listed, _probe, _brought]),
      );
    });
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } on FileSystemException {
        // A git just ended still holds a file (Windows).
      }
    });

    /// [dist] stands in for dist_test, in the app's directory of the checkout
    /// with its output directory.
    Future<({String state, String note})> run(
      String sha,
      List<String> files, {
      int Function(String app, Directory out, List<String> args)? dist,
      void Function(String work)? bootstrap,
      List<String>? commands,
    }) => cloudItest(
      id: _id,
      pr: '7',
      sha: sha,
      develop: develop,
      files: files,
      root: owner,
      state: Directory('${tmp.path}/state')..createSync(),
      workers: '${tmp.path}/workers.local.json',
      run:
          (
            String exe,
            List<String> args, {
            required String cwd,
            Map<String, String>? env,
            Duration? within,
          }) async {
            final String what = args.join(' ');
            commands?.add(what);
            if (what.contains('tool/bootstrap.')) {
              bootstrap?.call(cwd);
              return ProcessResult(0, 0, '', '');
            }
            if (exe == Platform.resolvedExecutable) {
              expect(env, <String, String>{
                'FUSHI_DIST_CONFIG': '${tmp.path}/workers.local.json',
              });
              final Directory out = Directory(
                args
                    .singleWhere((String a) => a.startsWith('--output-dir='))
                    .substring('--output-dir='.length),
              )..createSync(recursive: true);
              return ProcessResult(0, dist!(cwd, out, args), '', '');
            }
            return handoffProcess(
              exe,
              args,
              cwd: cwd,
              env: env,
              within: within,
            );
          },
    );

    void nothingLeft() {
      final Directory trees = Directory('${tmp.path}/fushi-wt');
      expect(trees.existsSync() ? trees.listSync() : <Object>[], isEmpty);
      expect(
        'worktree '.allMatches(
          _git(owner, <String>['worktree', 'list', '--porcelain']),
        ),
        hasLength(1),
      );
      expect(_git(owner, <String>['rev-parse', 'HEAD']), develop);
    }

    test('跑的是看过的那个提交，中途再推的不算；用主人自己的 dist_test；跑完不留东西', () async {
      final String sha = _push(session, 'claude/x');
      final List<String> commands = <String>[];
      late String ran;
      late List<String> given;
      final ({String state, String note}) o = await run(
        sha,
        <String>[_listed, _brought],
        commands: commands,
        bootstrap: (_) {
          _put(session, _listed, 'pushed since');
          _push(session, 'claude/x');
        },
        dist: (String app, Directory out, List<String> args) {
          ran = _git(app, <String>['rev-parse', 'HEAD']);
          given = args;
          expect(File('$app/$_listed').readAsStringSync(), '2');
          _batch(out, 1, 'local', 'windows', <String, String?>{
            _listed: null,
            _brought: null,
          });
          File('${out.path}/run.log').writeAsStringSync(
            'plan\nDIST TEST VERDICT: PASSED - 2 of 2 suites\n',
          );
          return 0;
        },
      );
      expect(ran, sha);
      expect(given.first, '$owner/fushi/tool/dist_test.dart');
      expect(given, containsAll(<String>['--itest', '--priority=normal']));
      expect(given.sublist(given.length - 2), <String>[_listed, _brought]);
      expect(commands.any((String c) => c.contains('setup_worktree')), isFalse);
      expect(o.state, 'done');
      expect(
        o.note.split('\n').first,
        '${sha.substring(0, 12)} of #7: '
        'DIST TEST VERDICT: PASSED - 2 of 2 suites (exit 0)',
      );
      expect(o.note, contains('GREEN  $_brought  local (windows)'));
      nothingLeft();
    });

    test('不在 develop 清单里的旧文件、指向别处的链接：什么都没建就退回', () async {
      final String sha = _push(session, 'claude/x');
      final ({String state, String note}) old = await run(sha, <String>[
        _probe,
      ]);
      expect(old.state, 'refused');
      expect(old.note, contains('on develop'));

      final String blob = _git(session, <String>[
        'rev-parse',
        'HEAD:fushi/$_brought',
      ]);
      _git(session, <String>[
        'update-index',
        '--cacheinfo',
        '120000,$blob,fushi/$_brought',
      ]);
      _git(session, <String>['commit', '--quiet', '-m', 'link']);
      _git(session, <String>['push', '--quiet', 'origin', 'claude/x']);
      final ({String state, String note}) link = await run(
        _git(session, <String>['rev-parse', 'HEAD']),
        <String>[_brought],
      );
      expect(link.state, 'refused');
      expect(link.note, contains('not a file'));

      _put(session, kDistItestManifestPath, _list(<String>['../x_test.dart']));
      final ({String state, String note}) list = await run(
        _push(session, 'claude/x'),
        <String>[_listed],
      );
      expect(list.state, 'refused');
      nothingLeft();
    });

    test('上一轮做到一半电脑停了：它留下的工作树这一轮收掉', () async {
      final String sha = _push(session, 'claude/x');
      _git(owner, <String>['fetch', '--quiet', 'origin', 'claude/x']);
      final String left = '${tmp.path}/fushi-wt/itest-left';
      _git(owner, <String>[
        'worktree',
        'add',
        '--quiet',
        '--detach',
        left,
        sha,
      ]);
      final Directory runs = Directory('${tmp.path}/state/itest-runs')
        ..createSync(recursive: true);
      File('${runs.path}/${'f' * 16}.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'pid': 1,
          'startedAt': '2026-01-01T00:00:00.000Z',
          'runId': 'x',
          'worktrees': <String>[left],
        }),
      );
      await run(sha, <String>[_listed], dist: (_, _, _) => 75);
      nothingLeft();
    });
  });

  test('告诉会话的：每个文件在每台机器上怎样、红的为什么、日志的末尾', () {
    final Directory out = Directory.systemTemp.createTempSync('cloud_itest');
    addTearDown(() => out.deleteSync(recursive: true));
    _batch(out, 1, 'local', 'windows', <String, String?>{
      _listed: null,
      _brought: 'Expected: 1\n  Actual: 2',
    });
    _batch(out, 2, 'self-mac', 'macos', <String, String?>{_listed: null});
    File('${out.path}/batches.jsonl').writeAsStringSync(
      '${jsonEncode(<String, Object?>{
        'batch': 3,
        'node': 'self-mac',
        'platform': 'macos',
        'purpose': 'first',
        'paths': <String>[_brought],
        'exitCode': null,
        'outcome': 'infra',
      })}\n{"cut sho',
      mode: FileMode.append,
    );
    File('${out.path}/run.log').writeAsStringSync(
      '${List<String>.generate(500, (int i) => 'line $i').join('\n')}\n'
      'DIST TEST VERDICT: FAILED - 1 batch\n',
    );
    final List<String> told = cloudItestReport(
      out,
      files: <String>[_listed, _brought, _probe],
      exitCode: 1,
      printed: '',
    ).split('\n');
    expect(told.first, 'DIST TEST VERDICT: FAILED - 1 batch (exit 1)');
    expect(
      told,
      containsAll(<String>[
        'GREEN  $_listed  local (windows)',
        'RED    $_brought  local (windows)',
        'GREEN  $_listed  self-mac (macos)',
        'NO RESULT  $_brought  self-mac (macos): infra',
        'NOT RUN    $_probe',
        '  Actual: 2',
        'line 499',
      ]),
    );
    expect(told, isNot(contains('line 100')));
  });

  test('没留下记录的：照它打印的说，不说成绿', () {
    expect(
      cloudItestReport(
        Directory('${Directory.systemTemp.path}/no such place'),
        files: <String>[_listed],
        exitCode: 71,
        printed: 'dist_test: no scheduler',
      ).split('\n'),
      <String>[
        'DIST TEST VERDICT: none, nothing is known (exit 71)',
        'NOT RUN    $_listed',
        '--- the end of the log',
        'dist_test: no scheduler',
      ],
    );
  });
}

String _git(String at, List<String> args) {
  final ProcessResult r = Process.runSync('git', <String>[
    '-C',
    at,
    '-c',
    'user.name=t',
    '-c',
    'user.email=t@localhost',
    '-c',
    'core.autocrlf=false',
    ...args,
  ]);
  expect(r.exitCode, 0, reason: '${args.join(' ')}: ${r.stderr}');
  return '${r.stdout}'.trim();
}

void _put(String checkout, String file, String text) =>
    File('$checkout/fushi/$file')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);

/// Commits all there is and pushes it to [branch]; the commit.
String _push(String checkout, String branch) {
  _git(checkout, <String>['add', '--all']);
  _git(checkout, <String>['commit', '--quiet', '-m', 'c']);
  _git(checkout, <String>['push', '--quiet', 'origin', 'HEAD:$branch']);
  return _git(checkout, <String>['rev-parse', 'HEAD']);
}

/// What dist_test leaves of a batch: file -> what drive said, null when green.
void _batch(
  Directory out,
  int batch,
  String node,
  String platform,
  Map<String, String?> files,
) {
  final bool ok = files.values.every((String? red) => red == null);
  File('${out.path}/batch-$batch.$node.jsonl').writeAsStringSync(
    expandDistItestReports(<String>[
      for (final MapEntry<String, String?> e in files.entries)
        distItestReport(
          path: e.key,
          exitCode: e.value == null ? 0 : 1,
          ms: 5,
          tail: e.value ?? '',
        ),
    ]).join('\n'),
  );
  File('${out.path}/batches.jsonl').writeAsStringSync(
    '${jsonEncode(<String, Object?>{'batch': batch, 'node': node, 'platform': platform, 'purpose': 'first', 'paths': files.keys.toList(), 'exitCode': ok ? 0 : 1, 'outcome': ok ? 'ok' : 'failed'})}\n',
    mode: FileMode.append,
  );
}
