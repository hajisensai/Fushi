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
            movesOn && done.length == 2 ? 'b' * 40 : _tip,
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
    final String path = args.last.substring('repos/$_repo/'.length);
    if (path == 'commits/develop') {
      return jsonEncode(<String, String>{'sha': _tip});
    }
    if (path == 'contents/fushi/pubspec.yaml?ref=$_tip') {
      return 'name: fushi\nversion: 3.5.0+1372\n';
    }
    if (path == 'git/matching-refs/tags/v3.5.0') {
      return jsonEncode(<Object?>[
        for (final String t in tags) <String, String>{'ref': 'refs/tags/$t'},
      ]);
    }
    if (path == 'contents/docs/release-notes?ref=$_tip') {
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

  Future<({String state, String note})> ask(String channel) => cloudRelease(
    repo: _repo,
    channel: channel,
    gh: call,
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
}
