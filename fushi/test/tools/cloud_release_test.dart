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
    this.paused = false,
    this.noTag = false,
  });
  final List<String> tags;
  final List<String> notes;
  final bool busy;
  final bool movesOn;
  final String? refuses;
  final bool silent;
  bool paused;

  /// How many variables come before the switch.
  int otherVariables = 0;

  /// The notes at the tip of develop; those of the commit are `notes`.
  String? notesOfDevelop = 'notes';

  /// The runs of the beta: their title, and whether the desktop half is out.
  String betaTitle = 'Release beta';
  bool desktopOut = true;

  /// GitHub does not create the tag of a release.
  final bool noTag;

  /// The value of the pause switch each time a build was started.
  final List<bool> pausedAtStart = <bool>[];

  /// What the pause switch was set to, in order, and its value at the tag.
  final List<bool> switched = <bool>[];
  bool? pausedAtTag;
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
      pausedAtStart.add(paused);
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
    if (args.first == 'variable') {
      expect(args[2], kPauseDebugVariable);
      paused = args[3] == '--body=true';
      switched.add(paused);
      return '';
    }
    if (args.first == 'run') {
      done.add(args.take(3).join(' '));
      return '';
    }
    if (args.contains('-X')) {
      pausedAtTag = paused;
      if (noTag) throw StateError('HTTP 422');
      done.add(args.skip(1).join(' '));
      return '';
    }
    final String path = args.last.substring('repos/$_repo/'.length);
    if (facts[path] case final Object? fact?) return jsonEncode(fact);
    if (path == 'commits/develop') {
      return jsonEncode(<String, String>{'sha': _tip});
    }
    // Every commit here is of one version.
    if (path.startsWith('contents/fushi/pubspec.yaml?ref=')) {
      return 'name: fushi\nversion: 3.5.0+1372\n';
    }
    if (path == 'git/matching-refs/tags/v') return '[]';
    if (path == 'git/matching-refs/tags/v3.5.0') {
      return jsonEncode(<Object?>[
        for (final String t in tags) <String, String>{'ref': 'refs/tags/$t'},
      ]);
    }
    if (path == 'contents/docs/release-notes?ref=$tip') {
      return jsonEncode(<Object?>[
        for (final String n in notes)
          <String, String>{'name': n, 'sha': 'notes'},
      ]);
    }
    if (path == 'contents/docs/release-notes?ref=develop') {
      return jsonEncode(<Object?>[
        if (notesOfDevelop case final String n)
          <String, String>{'name': '3.5.0.md', 'sha': n},
      ]);
    }
    if (path.startsWith('actions/variables?per_page=30&page=')) {
      final int page = int.parse(path.split('=').last);
      final List<Object?> all = <Object?>[
        for (int i = 0; i < otherVariables; i++)
          <String, String>{'name': 'V$i', 'value': 'true'},
        if (paused)
          <String, String>{'name': kPauseDebugVariable, 'value': 'true'},
      ];
      return jsonEncode(<String, Object?>{
        'variables': all.skip((page - 1) * 30).take(30).toList(),
      });
    }
    if (path.contains('&head_sha=')) {
      return jsonEncode(<String, Object?>{
        'workflow_runs': <Object?>[
          <String, Object?>{
            'id': path.contains('/release.yml/') ? 7 : 8,
            'head_sha': tip,
            'display_title': betaTitle,
          },
        ],
      });
    }
    if (RegExp(r'^actions/runs/\d+/jobs').hasMatch(path)) {
      final bool android = path.contains('/7/');
      return jsonEncode(<String, Object?>{
        'jobs': <Object?>[
          <String, String>{
            'name': android ? 'publish-android' : 'publish',
            'conclusion': android || desktopOut ? 'success' : 'failure',
          },
        ],
      });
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
    Future<String?> Function(String sha)? check,
  }) => cloudRelease(
    repo: _repo,
    channel: channel,
    gh: call,
    needs: needs,
    git: develop,
    stateOf: develop?.state,
    clear: clear,
    check: check ?? (String _) async => null,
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

  group('先过静态检查与守卫', () {
    test('问的是要发的那个提交；红了什么都不动，原话说出哪条红', () async {
      for (final String channel in kCloudReleaseChannels) {
        final _GitHub github = _GitHub();
        final List<String> checked = <String>[];
        final ({String state, String note}) o = await github.ask(
          channel,
          check: (String sha) async {
            checked.add(sha);
            expect(github.switched, isEmpty, reason: '没过之前不暂停调试版');
            return 'RED guard test/build/x_guard_test.dart: y';
          },
        );
        expect(o.state, 'refused');
        expect(o.note, contains('RED guard test/build/x_guard_test.dart: y'));
        expect(checked, <String>[_tip]);
        expect(github.done, isEmpty);
        expect(github.switched, isEmpty);
      }
    });

    test('本来就不能发的不白跑检查', () async {
      for (final _GitHub github in <_GitHub>[
        _GitHub(busy: true),
        _GitHub(notes: const <String>[]),
      ]) {
        final ({String state, String note}) o = await github.ask(
          'beta',
          check: (String _) async => fail('不该跑'),
        );
        expect(o.state, 'refused');
      }
      final ({String state, String note}) o = await _GitHub().ask(
        kCloudReleaseResumeDebug,
        check: (String _) async => fail('不该跑'),
      );
      expect(o.state, 'done');
    });

    test('检查期间 develop 又合了别的：照发查过的那个提交，不发新的', () async {
      final _GitHub github = _GitHub()
        ..facts['git/matching-refs/tags/ship-'] = const <Object?>[];
      final ({String state, String note}) o = await github.ask(
        'beta',
        check: (String _) async {
          github.facts['commits/develop'] = <String, String>{'sha': 'b' * 40};
          return null;
        },
      );
      expect(o.state, 'done', reason: o.note);
      final String tag = 'ship-${_tip.substring(0, 12)}';
      expect(github.done.first, contains('ref=refs/tags/$tag -f sha=$_tip'));
      expect(github.done.skip(1), <String>[
        for (final String w in kCloudReleaseWorkflows)
          'workflow run $w --repo=$_repo --ref=$tag -f channel=beta',
      ]);
    });
  });

  test('测试版先暂停调试版再开始；正式版不碰开关；恢复只关开关', () async {
    final _GitHub github = _GitHub();
    expect((await github.ask('beta')).note, contains('resume-debug'));
    expect(github.pausedAtStart, <bool>[true, true]);
    github.runs.clear();
    await github.ask('formal');
    expect(github.paused, isTrue, reason: '正式版还没确认没问题');
    github.done.clear();
    expect((await github.ask(kCloudReleaseResumeDebug)).state, 'done');
    expect(github.paused, isFalse);
    expect(github.done, isEmpty);

    final _GitHub formal = _GitHub();
    await formal.ask('formal');
    expect(formal.pausedAtStart, <bool>[false, false]);
  });

  test('测试版没发成：暂停跟着撤；本来就暂停的、撤不干净的照旧暂停', () async {
    final _GitHub moved = _GitHub(movesOn: true);
    await moved.ask('beta');
    expect(moved.paused, isFalse);
    final _GitHub was = _GitHub(movesOn: true, paused: true);
    await was.ask('beta');
    expect(was.paused, isTrue);
    final _GitHub unseen = _GitHub(silent: true);
    expect((await unseen.ask('beta')).note, contains('stay paused'));
    expect(unseen.paused, isTrue);
    final _GitHub refused = _GitHub(busy: true);
    await refused.ask('beta');
    expect(refused.paused, isFalse, reason: '没开始就没暂停');
  });

  test('点名的测试版：没选出提交不暂停；标签打不成，暂停跟着撤', () async {
    final Map<String, Object?> facts = <String, Object?>{
      'pulls/3': <String, Object?>{'merged': true, 'merge_commit_sha': _c(3)},
      'pulls/9': <String, Object?>{'merged': false},
      'git/matching-refs/tags/ship-': const <Object?>[],
    };
    final _Develop develop = _Develop(const <int, CloudReleaseState>{});
    final _GitHub refused = _GitHub()..facts.addAll(facts);
    expect(
      (await refused.ask('beta', needs: <String>['9'], develop: develop)).state,
      'refused',
    );
    expect(refused.switched, isEmpty);

    final _GitHub github = _GitHub()
      ..facts.addAll(facts)
      ..tip = _c(3);
    await github.ask('beta', needs: <String>['3'], develop: develop);
    expect(github.pausedAtTag, isTrue);
    expect(github.pausedAtStart, <bool>[true, true]);

    final _GitHub untagged = _GitHub(noTag: true)
      ..facts.addAll(facts)
      ..tip = _c(3);
    final ({String state, String note}) o = await untagged.ask(
      'beta',
      needs: <String>['3'],
      develop: develop,
    );
    expect(o.state, 'failed');
    expect(o.note, contains('HTTP 422'));
    expect(untagged.switched, <bool>[true, false]);
    expect(untagged.done, isEmpty);
  });

  group('不点名的正式版：发试用过的那个测试版的提交', () {
    _GitHub after(List<Object?> tags, {int chosen = 4}) => _GitHub()
      ..tip = _c(chosen)
      ..facts.addAll(<String, Object?>{
        'git/matching-refs/tags/v': tags,
        'git/matching-refs/tags/ship-': const <Object?>[],
      });

    test('取最新的测试版，不取 develop 顶端；之后合的列出来', () async {
      final _GitHub github = after(<Object?>[
        _tag('v3.4.2', 1),
        _tag('v3.5.0-beta.90', 3),
        _tag('v3.5.0-beta.100', 4),
      ]);
      final ({String state, String note}) o = await github.ask(
        'formal',
        develop: _Develop(<int, CloudReleaseState>{
          4: (gate: 'passed', packages: ''),
        }, tip: 7),
      );
      expect(o.state, 'done', reason: o.note);
      expect(
        github.done.last,
        'workflow run release-desktop.yml --repo=$_repo '
        '--ref=ship-${_c(4).substring(0, 12)} -f channel=formal',
      );
      expect(o.note, contains('the commit of v3.5.0-beta.100'));
      expect(o.note, contains('nothing is compiled again'));
      expect(o.note, contains('not in it: 3'));
      expect(o.note, allOf(contains('merge 5'), isNot(contains('merge 4'))));
      expect(github.switched, isEmpty);
    });

    test('只发成一半的测试版不算试用过：不发，要求点名', () async {
      final _Develop develop = _Develop(const <int, CloudReleaseState>{});
      final _GitHub half = after(<Object?>[
        _tag('v3.5.0-beta.90', 3),
        _tag('v3.5.0-beta.100', 4),
      ])..desktopOut = false;
      final ({String state, String note}) o = await half.ask(
        'formal',
        develop: develop,
      );
      expect(o.state, 'refused');
      expect(o.note, contains('release-desktop.yml did not publish it'));
      expect(half.done, isEmpty);
      for (final (String title, String state) in <(String, String)>[
        ('Build Release APK', 'done'),
        ('Release formal', 'refused'),
      ]) {
        final _GitHub github = after(<Object?>[_tag('v3.5.0-beta.100', 4)])
          ..betaTitle = title;
        expect((await github.ask('formal', develop: develop)).state, state);
      }
    });

    test('develop 上的公告不是那个提交里的：不发，点名的也查', () async {
      for (final List<String> needs in <List<String>>[
        <String>[],
        <String>[_c(4)],
      ]) {
        for (final (String? develop, List<String> own, String state)
            in <(String?, List<String>, String)>[
              ('other', <String>['3.5.0.md'], 'refused'),
              ('notes', <String>[], 'refused'),
              (null, <String>['3.5.0.md'], 'done'),
            ]) {
          final _GitHub github = _GitHub(notes: own)
            ..tip = _c(4)
            ..notesOfDevelop = develop
            ..facts.addAll(<String, Object?>{
              'git/matching-refs/tags/v': <Object?>[_tag('v3.5.0-beta.100', 4)],
              'git/matching-refs/tags/ship-': const <Object?>[],
            });
          final ({String state, String note}) o = await github.ask(
            'formal',
            needs: needs,
            develop: _Develop(const <int, CloudReleaseState>{}),
          );
          expect(o.state, state, reason: o.note);
          if (state == 'refused') expect(o.note, contains('another beta'));
        }
      }
    });

    test('那个测试版已经转成正式版，或有更新的正式版：照旧发顶端', () async {
      for (final String formal in <String>['v3.5.0', 'v3.5.1', 'v4.0.0']) {
        final _GitHub github = after(<Object?>[
          _tag('v3.5.0-beta.100', 4),
          _tag(formal, 5),
        ])..tip = _tip;
        expect((await github.ask('formal')).state, 'done');
        expect(github.done.first, contains('--ref=develop'));
      }
    });

    test('develop 已经换了版本号，或测试版不在 develop 上：不猜', () async {
      final _GitHub raised = after(<Object?>[_tag('v3.4.9-beta.100', 4)]);
      final ({String state, String note}) o = await raised.ask(
        'formal',
        develop: _Develop(const <int, CloudReleaseState>{}),
      );
      expect(o.state, 'refused');
      expect(o.note, contains('develop is at 3.5.0'));
      final _GitHub away = after(<Object?>[_tag('v3.5.0-beta.100', 30)]);
      expect(
        (await away.ask(
          'formal',
          develop: _Develop(const <int, CloudReleaseState>{}),
        )).state,
        'refused',
      );
      expect(<String>[...raised.done, ...away.done], isEmpty);
    });
  });

  test('已发过的版本不开始正式版；没写公告的，测试版和正式版都不开始', () async {
    for (final _GitHub github in <_GitHub>[
      _GitHub(tags: <String>['v3.5.0']),
      _GitHub(notes: <String>['3.4.2.md']),
    ]) {
      expect((await github.ask('formal')).state, 'refused');
      expect(github.done, isEmpty);
    }
    expect((await _GitHub(tags: <String>['v3.5.0']).ask('beta')).state, 'done');
    final _GitHub bare = _GitHub(notes: <String>['3.4.2.md']);
    final ({String state, String note}) o = await bare.ask('beta');
    expect(o.state, 'refused');
    expect(o.note, contains('docs/release-notes/3.5.0.md'));
    expect(<Object>[...bare.done, ...bare.switched], isEmpty);
  });

  test('暂停开关排在第一页之后也看得见，不会把别人设的暂停撤掉', () async {
    for (final int others in <int>[29, 30, 61]) {
      final _GitHub github = _GitHub(movesOn: true, paused: true)
        ..otherVariables = others;
      await github.ask('beta');
      expect(github.switched, isEmpty, reason: '$others');
      final _GitHub off = _GitHub()..otherVariables = others;
      await off.ask('beta');
      expect(off.switched, <bool>[true], reason: '$others');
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
      int? broken,
    }) {
      github.tip = _c(chosen);
      return github.ask(
        channel,
        needs: needs,
        develop: _Develop(states, broken: broken),
      );
    }

    const CloudReleaseState ready = (gate: 'passed', packages: '');
    const CloudReleaseState red = (gate: 'red', packages: 'red');
    const CloudReleaseState open = (gate: 'open', packages: 'no run');

    test('取最早一个没红的；包齐了直接转正，写明多带了什么', () async {
      final ({String state, String note}) o = await ask(
        <String>['#3', _c(2)],
        <int, CloudReleaseState>{3: red, 4: red, 5: ready, 6: ready},
        chosen: 5,
      );
      expect(o.state, 'done', reason: o.note);
      expect(github.done, <String>[
        '-X POST repos/$_repo/git/refs -f ref=refs/tags/ship-${_c(5).substring(0, 12)} -f sha=${_c(5)}',
        for (final String w in kCloudReleaseWorkflows)
          'workflow run $w --repo=$_repo --ref=ship-${_c(5).substring(0, 12)} -f channel=beta',
      ]);
      expect(o.note, contains('chosen: ${_c(5)}'));
      expect(o.note, contains('nothing is compiled again'));
      expect(o.note, contains('2 merge(s) later than needed'));
      // 2 和 3 是要的；4、5 是多带的；上一个测试版（1）之前的不算。
      expect(o.note, contains('since v3.5.0-beta.1: 2\n'));
      expect(o.note, allOf(contains('merge 4'), contains('merge 5')));
      expect(o.note, isNot(contains('merge 3')));
      expect(o.note, isNot(contains('merge 1')));
      expect(o.note, isNot(contains('faster')));
    });

    test('缺包就现编，不为更快往后跳；更快的只列出来和它多带的', () async {
      final ({String state, String note}) o = await ask(
        <String>['3'],
        <int, CloudReleaseState>{3: red, 4: open, 5: open, 6: ready},
        chosen: 4,
      );
      expect(o.state, 'done', reason: o.note);
      expect(o.note, contains('it is compiled for this release'));
      expect(
        github.done.last,
        contains('--ref=ship-${_c(4).substring(0, 12)}'),
      );
      final String faster = o.note.substring(o.note.indexOf('faster'));
      expect(faster, contains('${_c(6)} passed the gate and is built'));
      expect(faster, contains('2 more merge(s)'));
      expect(faster, allOf(contains('merge 5'), contains('merge 6')));
      expect(faster, isNot(contains('merge 4')));
    });

    test('选好之后找更快的那个时出错：只丢提示，照发；还没选好就失败', () async {
      final ({String state, String note}) o = await ask(
        <String>['3'],
        <int, CloudReleaseState>{3: red, 4: open, 6: ready},
        chosen: 4,
        broken: 5,
      );
      expect(o.state, 'done', reason: o.note);
      expect(o.note, isNot(contains('faster')));
      await expectLater(
        ask(<String>['3'], <int, CloudReleaseState>{3: red}, broken: 4),
        throwsStateError,
      );
    });

    test('看多少个提交有上限', () async {
      final _Develop develop = _Develop(<int, CloudReleaseState>{
        for (int i = 0; i < 60; i++) i: red,
      }, tip: 59);
      github.tip = _c(3);
      final ({String state, String note}) o = await github.ask(
        beta,
        needs: <String>['3'],
        develop: develop,
      );
      expect(o.state, 'refused');
      expect(o.note, contains('the first $kCloudReleaseLook were looked at'));
      expect(develop.asked, kCloudReleaseLook);
    });

    test('全红、没合并、不在 develop 上、已经发过的：不发', () async {
      final Map<int, CloudReleaseState> allRed = <int, CloudReleaseState>{
        for (int i = 0; i <= 7; i++) i: red,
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
String _c(int n) => n < 0 ? _tip : 'c${n}f'.padRight(40, '0');

Map<String, Object?> _tag(String name, int n) => <String, Object?>{
  'ref': 'refs/tags/$name',
  'object': <String, String>{'sha': _c(n), 'type': 'commit'},
};

class _Develop implements CloudReleaseGit {
  _Develop(this.states, {this.tip = 7, this.broken});

  /// The commit whose state GitHub does not tell.
  final int? broken;
  final Map<int, CloudReleaseState> states;
  final int tip;

  /// How often the state of a commit was asked for.
  int asked = 0;

  int? _n(String sha) {
    for (int i = 0; i <= tip; i++) {
      if (_c(i) == sha) return i;
    }
    return null;
  }

  Future<CloudReleaseState> state(String sha) async {
    asked++;
    if (broken != null && _n(sha) == broken) throw StateError('HTTP 502');
    return states[_n(sha)] ?? (gate: 'open', packages: 'no run');
  }

  @override
  Future<List<String>> develop(int most) async => <String>[
    for (int i = tip; i >= 0; i--) _c(i),
  ];

  @override
  Future<String?> full(String commit) async => commit;

  @override
  Future<bool> within(String a, String b) async {
    final int? i = _n(a);
    final int? j = _n(b);
    return i != null && j != null && i <= j;
  }

  @override
  Future<List<String>> merges(String from, String to) async => <String>[
    for (int i = _n(to)!; i > _n(from)!; i--) '${_c(i)} merge $i',
  ];
}
