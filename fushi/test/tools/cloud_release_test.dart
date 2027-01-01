// Starting a release for a cloud session (tool/cloud_release.dart): both
// workflows from one commit of develop, or nothing. GitHub is a fake that
// records what it was told.
@TestOn('vm')
library;

import 'dart:convert';

import 'package:test/test.dart';

import '../../tool/cloud_release.dart';

const String _repo = 'hajisensai/Fushi';
final String _tip = 'a' * 40;

class _GitHub {
  _GitHub({
    this.tags = const <String>['v3.5.0-beta.7'],
    this.notes = const <String>['3.5.0.md'],
    this.busy = false,
    this.movesOn = false,
    this.refuses,
    this.silent = false,
  });
  final List<String> tags;
  final List<String> notes;
  final bool busy;
  final bool movesOn;
  final String? refuses;
  final bool silent;
  final List<String> done = <String>[];

  /// Other answers of the API, by path.
  final Map<String, Object?> facts = <String, Object?>{};

  /// The commit that `develop` or a tag of this release stands for.
  String tip = _tip;
  final Map<String, List<Map<String, Object?>>> runs =
      <String, List<Map<String, Object?>>>{};

  Map<String, Object?> _run(int id, String sha, String status) =>
      <String, Object?>{
        'id': id,
        'head_sha': sha,
        'html_url': 'https://github.com/run/$id',
        'status': status,
      };

  Future<String> call(List<String> args) async {
    if (args.first == 'workflow') {
      final String w = args[2];
      if (w == refuses) throw StateError('HTTP 403');
      done.add(args.join(' '));
      if (!silent) {
        (runs[w] ??= <Map<String, Object?>>[]).insert(
          0,
          _run(
            100 + done.length,
            movesOn && done.length == 2 ? 'b' * 40 : tip,
            'queued',
          ),
        );
      }
      return '';
    }
    if (args.first == 'run') {
      done.add(args.take(3).join(' '));
      return '';
    }
    if (args.contains('-X')) {
      done.add(args.skip(1).join(' '));
      return '';
    }
    final String path = args.last.substring('repos/$_repo/'.length);
    if (facts[path] case final Object? fact?) return jsonEncode(fact);
    if (path == 'commits/develop') {
      return jsonEncode(<String, String>{'sha': _tip});
    }
    if (path == 'contents/fushi/pubspec.yaml?ref=$tip') {
      return 'name: fushi\nversion: 3.5.0+1372\n';
    }
    if (path == 'git/matching-refs/tags/v3.5.0') {
      return jsonEncode(<Object?>[
        for (final String t in tags) <String, String>{'ref': 'refs/tags/$t'},
      ]);
    }
    if (path == 'contents/docs/release-notes?ref=$tip') {
      return jsonEncode(<Object?>[
        for (final String n in notes) <String, String>{'name': n},
      ]);
    }
    final String w = path.split('/')[2];
    return jsonEncode(<String, Object?>{
      'workflow_runs': <Object?>[
        ...?runs[w],
        _run(1, _tip, busy ? 'waiting' : 'completed'),
      ],
    });
  }

  Future<({String state, String note})> ask(
    String channel, {
    List<String> needs = const <String>[],
    _Develop? develop,
    Future<String> Function()? clear,
  }) => cloudRelease(
    repo: _repo,
    channel: channel,
    gh: call,
    needs: needs,
    git: develop?.git,
    stateOf: develop?.state,
    clear: clear,
    sleep: (Duration _) async {},
  );
}

void main() {
  for (final String channel in kCloudReleaseChannels) {
    test('$channel：安卓和桌面都从 develop 的同一个提交开始', () async {
      final _GitHub github = _GitHub();
      final ({String state, String note}) o = await github.ask(channel);
      expect(o.state, 'done', reason: o.note);
      expect(github.done, <String>[
        for (final String w in kCloudReleaseWorkflows)
          'workflow run $w --repo=$_repo --ref=develop -f channel=$channel',
      ]);
      expect(o.note, contains(_tip));
      expect(o.note, contains('https://github.com/run/101'));
      expect(o.note, contains('https://github.com/run/102'));
    });
  }

  test('正式版：已发过的版本、没写公告的版本不开始；测试版不看这两样', () async {
    for (final _GitHub github in <_GitHub>[
      _GitHub(tags: <String>['v3.5.0']),
      _GitHub(notes: <String>['3.4.2.md']),
    ]) {
      expect((await github.ask('formal')).state, 'refused');
      expect(github.done, isEmpty);
      expect((await github.ask('beta')).state, 'done');
    }
  });

  test('同一个提交已有一轮没结束：不再开一轮', () async {
    final _GitHub github = _GitHub(busy: true);
    expect((await github.ask('beta')).state, 'refused');
    expect(github.done, isEmpty);
  });

  test('中间有人合了东西，两条不是同一个提交：都撤掉', () async {
    final _GitHub github = _GitHub(movesOn: true);
    expect((await github.ask('beta')).state, 'failed');
    expect(github.done.skip(2), <String>['run cancel 101', 'run cancel 102']);
  });

  test('只开成一条：那一条撤掉，不发半截；看不到那一轮也说失败', () async {
    final _GitHub half = _GitHub(refuses: 'release-desktop.yml');
    final ({String state, String note}) o = await half.ask('formal');
    expect(o.state, 'failed');
    expect(o.note, contains('HTTP 403'));
    expect(half.done.skip(1), <String>['run cancel 101']);
    expect((await _GitHub(silent: true).ask('beta')).state, 'failed');
  });

  group('点名要哪些改动：发包含它们的最早一个', () {
    const String beta = 'beta';
    late _GitHub github;
    setUp(() {
      github = _GitHub();
      github.facts.addAll(<String, Object?>{
        for (int n = 0; n < 10; n++)
          'pulls/$n': <String, Object?>{
            'merged': n < 9,
            'merge_commit_sha': _c(n),
          },
        'git/matching-refs/tags/v': <Object?>[_tag('v3.5.0-beta.1', 1)],
        'git/matching-refs/tags/ship-': const <Object?>[],
      });
    });

    Future<({String state, String note})> ask(
      List<String> needs,
      Map<int, CloudReleaseState> states, {
      int chosen = -1,
      String channel = beta,
    }) {
      github.tip = _c(chosen);
      return github.ask(channel, needs: needs, develop: _Develop(states));
    }

    const CloudReleaseState ready = (gate: 'passed', packages: '');
    const CloudReleaseState red = (gate: 'red', packages: 'red');
    const CloudReleaseState open = (gate: 'open', packages: 'no run');

    test('有过了门又编好的，就发其中最早的，不带后面的', () async {
      final ({String state, String note}) o = await ask(
        <String>['#3', _c(2)],
        <int, CloudReleaseState>{3: red, 4: open, 5: ready, 6: ready},
        chosen: 5,
      );
      expect(o.state, 'done', reason: o.note);
      expect(github.done, <String>[
        '-X POST repos/$_repo/git/refs -f ref=refs/tags/ship-${_c(5).substring(0, 12)} -f sha=${_c(5)}',
        for (final String w in kCloudReleaseWorkflows)
          'workflow run $w --repo=$_repo --ref=ship-${_c(5).substring(0, 12)} -f channel=beta',
      ]);
      expect(o.note, contains('chosen: ${_c(5)}'));
      expect(o.note, contains('2 merge(s) later than needed'));
      // 2 和 3 是要的；4、5 是多带的；上一个测试版（1）之前的不算。
      expect(o.note, contains('since v3.5.0-beta.1: 2\n'));
      expect(o.note, allOf(contains('merge 4'), contains('merge 5')));
      expect(o.note, isNot(contains('merge 3')));
      expect(o.note, isNot(contains('merge 1')));
    });

    test('没有编好的：对最早一个没红的提交现编', () async {
      final ({String state, String note}) o = await ask(
        <String>['3'],
        <int, CloudReleaseState>{3: red, 4: open, 5: open},
        chosen: 4,
      );
      expect(o.state, 'done', reason: o.note);
      expect(o.note, contains('it is compiled for this release'));
      expect(
        github.done.last,
        contains('--ref=ship-${_c(4).substring(0, 12)}'),
      );
    });

    test('全红、没合并、不在 develop 上、已经发过的：不发', () async {
      final Map<int, CloudReleaseState> allRed = <int, CloudReleaseState>{
        for (int i = 0; i < _Develop.tip + 1; i++) i: red,
      };
      for (final (List<String> needs, String why) in <(List<String>, String)>[
        (<String>['3'], 'red on every commit'),
        (<String>['9'], 'not merged'),
        (<String>['f' * 40], 'not on develop'),
      ]) {
        final ({String state, String note}) o = await ask(needs, allRed);
        expect(o.state, 'refused');
        expect(o.note, contains(why));
      }
      final ({String state, String note}) out = await ask(
        <String>['1'],
        <int, CloudReleaseState>{1: ready},
      );
      expect(out.state, 'refused');
      expect(out.note, contains('v3.5.0-beta.1 has it'));
      expect(github.done, isEmpty);
    });

    test('临时标签：两条都发成了的删掉，还可能重跑的留着', () async {
      github.facts['git/matching-refs/tags/ship-'] = <Object?>[
        _tag('ship-old', 1),
        _tag('ship-red', 2),
      ];
      for (final String w in kCloudReleaseWorkflows) {
        github.runs[w] = <Map<String, Object?>>[
          github._run(50, _c(1), 'completed')..['conclusion'] = 'success',
          github._run(51, _c(2), 'completed')..['conclusion'] = 'failure',
        ];
      }
      await ask(<String>['3'], <int, CloudReleaseState>{3: ready}, chosen: 3);
      expect(github.done.where((String d) => d.contains('DELETE')), <String>[
        '-X DELETE repos/$_repo/git/refs/tags/ship-old',
      ]);
    });
  });

  test('触发完撤旧的那些轮；撤不成也不算发版失败', () async {
    final _GitHub github = _GitHub();
    final ({String state, String note}) o = await github.ask(
      'beta',
      clear: () async {
        expect(github.done, hasLength(2));
        return 'two gone';
      },
    );
    expect(o.note, contains('two gone'));
    final ({String state, String note}) bad = await _GitHub().ask(
      'beta',
      clear: () async => throw StateError('no node'),
    );
    expect(bad.state, 'done');
    expect(bad.note, contains('no node'));
    bool asked = false;
    await _GitHub(
      silent: true,
    ).ask('beta', clear: () async => '${asked = true}');
    expect(asked, isFalse);
  });
}

/// Commit [n] of a develop that is one straight line.
String _c(int n) => n < 0 ? _tip : 'c$n'.padRight(40, '0');

Map<String, Object?> _tag(String name, int n) => <String, Object?>{
  'ref': 'refs/tags/$name',
  'object': <String, String>{'sha': _c(n), 'type': 'commit'},
};

class _Develop {
  _Develop(this.states);
  final Map<int, CloudReleaseState> states;
  static const int tip = 7;

  int? _n(String sha) {
    for (int i = 0; i <= tip; i++) {
      if (_c(i) == sha) return i;
    }
    return null;
  }

  Future<CloudReleaseState> state(String sha) async =>
      states[_n(sha)] ?? (gate: 'open', packages: 'no run');

  Future<({int code, String out})> git(List<String> args) async {
    switch (args.first) {
      case 'fetch':
        return (code: 0, out: '');
      case 'rev-list':
        return (
          code: 0,
          out: <String>[for (int i = tip; i >= 0; i--) _c(i)].join('\n'),
        );
      case 'rev-parse':
        return (code: 0, out: args.last.replaceFirst('^{commit}', ''));
      case 'merge-base':
        final int? a = _n(args[2]);
        final int? b = _n(args[3]);
        return (code: a != null && b != null && a <= b ? 0 : 1, out: '');
      case 'log':
        final List<String> ends = args.last.split('..');
        return (
          code: 0,
          out: <String>[
            for (int i = _n(ends[1])!; i > _n(ends[0])!; i--)
              '${_c(i)} merge $i',
          ].join('\n'),
        );
    }
    throw StateError(args.join(' '));
  }
}
