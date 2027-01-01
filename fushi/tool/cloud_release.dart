// Starting a release for a cloud session (fushi-handoff release, in
// cloud_handoff.dart). The token of such a session has no Actions write
// access, so it cannot dispatch a workflow; the owner's machine does it.
//
// What it starts is published without anybody's approval once the release gate
// (docs/agent/release.md) is green, so it is both halves of one commit of
// `develop` or none: whatever was started when something goes wrong is
// cancelled. Only these two channels, no tag or title of the session's own.
//
// Which commit: the session may name what this release is for, pull requests or
// commits (`fushi-handoff release beta 6216 6190`). Then it is not the tip of
// `develop` but the earliest commit there that has all of them: one that passed
// the gate and whose packages are built already when there is one (they are
// published without compiling, docs/agent/release.md), else the earliest whose
// tests are not known to be red. Nothing named: the tip.

import 'dart:convert';

/// The channels somebody has to start. Not `debug`: every merge publishes it.
const Set<String> kCloudReleaseChannels = <String>{'beta', 'formal'};

/// Android, and the desktop and Apple packages: one release is both.
const List<String> kCloudReleaseWorkflows = <String>[
  'release.yml',
  'release-desktop.yml',
];

/// A pull request number or a commit of the repository.
final RegExp kCloudReleaseNeed = RegExp(r'^(#?[1-9]\d{0,6}|[0-9a-f]{7,40})$');

/// The tags a release of a commit that is not the tip is dispatched on.
const String _kShip = 'ship-';

/// How far back from the tip a wanted change is looked for.
const int _kLine = 400;

/// What is known of a commit: may it be published (`passed`), not at all
/// (`red`), or is it not known yet (`open`); why its packages have to be
/// compiled, empty when they are built (tool/release_promote.py ready).
typedef CloudReleaseState = ({String gate, String packages});

typedef _Run = ({int id, String sha, String url, bool over, bool green});
typedef _Git = Future<({int code, String out})> Function(List<String> args);

/// The commit to release, or why none.
typedef _Pick = ({String? sha, String note});

/// The earliest commit of `develop` with all of [needs]. [git] runs in a
/// checkout whose `origin` is [repo].
Future<_Pick> _pick({
  required String repo,
  required String channel,
  required List<String> needs,
  required Future<Object?> Function(String path) api,
  required _Git git,
  required Future<CloudReleaseState> Function(String sha) stateOf,
}) async {
  Future<String> out(List<String> args) async {
    final ({int code, String out}) r = await git(args);
    if (r.code != 0) throw StateError('git ${args.first}: ${r.out}');
    return r.out.trim();
  }

  Future<bool> within(String a, String b) async =>
      (await git(<String>['merge-base', '--is-ancestor', a, b])).code == 0;

  await out(<String>[
    'fetch',
    '-q',
    '--no-tags',
    'origin',
    '+refs/heads/develop:refs/remotes/origin/develop',
  ]);
  // Oldest first; each is what develop was after one merge.
  final List<String> line = (await out(<String>[
    'rev-list',
    '--first-parent',
    '--max-count=$_kLine',
    'refs/remotes/origin/develop',
  ])).split('\n').reversed.toList();

  final Set<int> wanted = <int>{};
  for (final String need in needs) {
    String sha = need;
    if (RegExp(r'^#?\d{1,7}$').hasMatch(need)) {
      final Map<Object?, Object?> pull =
          (await api('pulls/${need.replaceFirst('#', '')}'))!
              as Map<Object?, Object?>;
      if (pull['merged'] != true) {
        return (sha: null, note: '$need is not merged');
      }
      sha = pull['merge_commit_sha']! as String;
    }
    final ({int code, String out}) full = await git(<String>[
      'rev-parse',
      '--verify',
      '-q',
      '$sha^{commit}',
    ]);
    if (full.code != 0 || !await within(full.out.trim(), line.last)) {
      return (sha: null, note: '$need is not on develop');
    }
    int low = 0;
    int high = line.length - 1;
    while (low < high) {
      final int middle = (low + high) ~/ 2;
      if (await within(full.out.trim(), line[middle])) {
        high = middle;
      } else {
        low = middle + 1;
      }
    }
    wanted.add(low);
  }
  final int first = wanted.reduce((int a, int b) => a > b ? a : b);

  final List<CloudReleaseState> states = <CloudReleaseState>[];
  int? at;
  for (int i = first; i < line.length && at == null; i++) {
    states.add(await stateOf(line[i]));
    if (states.last.gate == 'passed' && states.last.packages.isEmpty) at = i;
  }
  final bool built = at != null;
  if (at == null) {
    final int open = states.indexWhere(
      (CloudReleaseState s) => s.gate != 'red',
    );
    if (open < 0) {
      return (
        sha: null,
        note:
            'the tests are red on every commit of develop that has all of '
            '${needs.join(', ')}: repair develop first',
      );
    }
    at = first + open;
  }
  final String sha = line[at];

  // The releases of this channel, newest first.
  final RegExp mine = RegExp(
    channel == 'formal'
        ? r'^refs/tags/v(\d+)\.(\d+)\.(\d+)$'
        : r'^refs/tags/v(\d+)\.(\d+)\.(\d+)-beta\.(\d+)$',
  );
  final List<({String tag, String sha, List<int> at})> released =
      <({String tag, String sha, List<int> at})>[
        for (final Object? t
            in (await api('git/matching-refs/tags/v'))! as List<Object?>)
          if (mine.firstMatch((t! as Map)['ref']! as String)
              case final RegExpMatch m)
            (
              tag: m[0]!.substring('refs/tags/'.length),
              sha: ((t as Map)['object']! as Map)['sha']! as String,
              at: <int>[
                for (int g = 1; g <= m.groupCount; g++) int.parse(m[g]!),
              ],
            ),
      ]..sort((a, b) {
        for (int i = 0; i < a.at.length; i++) {
          if (a.at[i] != b.at[i]) return b.at[i].compareTo(a.at[i]);
        }
        return 0;
      });
  String? before;
  String? since;
  for (final ({String tag, String sha, List<int> at}) r in released.take(15)) {
    if (await within(sha, r.sha)) {
      return (
        sha: null,
        note: '${needs.join(', ')} went out already: ${r.tag} has it',
      );
    }
    if (before == null && await within(r.sha, sha)) {
      before = r.sha;
      since = r.tag;
    }
  }

  final List<String> asked = <String>[for (final int i in wanted) line[i]];
  final List<String> more = <String>[
    for (final String l in (await out(<String>[
      'log',
      '--first-parent',
      '--format=%H %s',
      if (before != null) '$before..$sha' else '${line[first]}..$sha',
    ])).split('\n'))
      if (l.isNotEmpty && !asked.any(l.startsWith))
        '  ${l.substring(0, 9)} ${l.substring(l.indexOf(' ') + 1)}',
  ];
  return (
    sha: sha,
    note: <String>[
      'chosen: $sha, the earliest commit of develop with ${needs.join(', ')} '
          '${built ? 'that passed the gate and is built: nothing is compiled again' : 'whose tests are not red; it is compiled for this release'}'
          '${at == first ? '' : ' (${at - first} merge(s) later than needed)'}',
      if (!built) 'not built as it is: ${states[at - first].packages}',
      'not asked for but in it, since ${since ?? 'the changes asked for'}: '
          '${more.isEmpty ? 'nothing' : more.length}',
      ...more.take(60),
      if (more.length > 60) '  and ${more.length - 60} more',
    ].join('\n'),
  );
}

/// Dispatches [channel] of both workflows on `develop` of [repo] and says
/// which runs came of it. [needs]: see the head of this file; [git] and
/// [stateOf] are asked only for them. [gh] throws when GitHub refuses.
/// [clear] takes away the older runs that hold the machines this release
/// waits for (tool/ci_queue.mjs sweep) and says what it did.
Future<({String state, String note})> cloudRelease({
  required String repo,
  required String channel,
  required Future<String> Function(List<String> args) gh,
  List<String> needs = const <String>[],
  _Git? git,
  Future<CloudReleaseState> Function(String sha)? stateOf,
  Future<String> Function()? clear,
  Future<void> Function(Duration d) sleep = Future<void>.delayed,
}) async {
  Future<Object?> api(String path) async =>
      jsonDecode(await gh(<String>['api', 'repos/$repo/$path']));

  Future<String> raw(String path, String sha) => gh(<String>[
    'api',
    '-H',
    'Accept: application/vnd.github.raw',
    'repos/$repo/contents/$path?ref=$sha',
  ]);

  Future<List<_Run>> dispatched(String workflow) async {
    final Object? got = await api(
      'actions/workflows/$workflow/runs?event=workflow_dispatch&per_page=30',
    );
    return <_Run>[
      for (final Object? r in (got! as Map)['workflow_runs']! as List<Object?>)
        if (r is Map)
          (
            id: r['id']! as int,
            sha: r['head_sha']! as String,
            url: r['html_url']! as String,
            over: r['status'] == 'completed',
            green: r['conclusion'] == 'success',
          ),
    ];
  }

  final String sha;
  String chosen = '';
  if (needs.isEmpty) {
    sha =
        ((await api('commits/develop'))! as Map<Object?, Object?>)['sha']!
            as String;
  } else {
    final _Pick pick = await _pick(
      repo: repo,
      channel: channel,
      needs: needs,
      api: api,
      git: git!,
      stateOf: stateOf!,
    );
    if (pick.sha == null) return (state: 'refused', note: pick.note);
    sha = pick.sha!;
    chosen = pick.note;
  }
  final String? version = RegExp(
    r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)',
    multiLine: true,
  ).firstMatch(await raw('fushi/pubspec.yaml', sha))?[1];
  if (version == null) {
    return (state: 'failed', note: 'no version in fushi/pubspec.yaml at $sha');
  }
  if (channel == 'formal') {
    // A list, not one release by its tag: that one is an error when missing,
    // and an error must not pass for "not released yet".
    final List<Object?> tags =
        (await api('git/matching-refs/tags/v$version'))! as List<Object?>;
    if (tags.any((Object? t) => (t! as Map)['ref'] == 'refs/tags/v$version')) {
      return (
        state: 'refused',
        note:
            'v$version is released already: raise the version in '
            'fushi/pubspec.yaml on develop first',
      );
    }
    final List<Object?> notes =
        (await api('contents/docs/release-notes?ref=$sha'))! as List<Object?>;
    if (!notes.any((Object? f) => (f! as Map)['name'] == '$version.md')) {
      return (
        state: 'refused',
        note:
            'docs/release-notes/$version.md is not in $sha: the notes are '
            'read when the build starts',
      );
    }
  }

  final Map<String, Set<int>> before = <String, Set<int>>{};
  final List<_Run> earlier = <_Run>[];
  for (final String w in kCloudReleaseWorkflows) {
    final List<_Run> runs = await dispatched(w);
    earlier.addAll(runs);
    before[w] = <int>{for (final _Run r in runs) r.id};
    for (final _Run r in runs) {
      if (r.sha == sha && !r.over) {
        return (
          state: 'refused',
          note: 'a release of $sha is under way already: ${r.url}',
        );
      }
    }
  }

  // A workflow is dispatched on a branch or a tag, not on a commit. The tag stays
  // while its runs may still be tried again: a checkout asks for it by name.
  String ref = 'develop';
  if (needs.isNotEmpty) {
    ref = '$_kShip${sha.substring(0, 12)}';
    bool there = false;
    for (final Object? t
        in (await api('git/matching-refs/tags/$_kShip'))! as List<Object?>) {
      final String name = ((t! as Map)['ref']! as String).substring(
        'refs/tags/'.length,
      );
      final Object? at = ((t as Map)['object']! as Map)['sha'];
      if (name == ref) {
        there = true;
        continue;
      }
      final Iterable<_Run> its = earlier.where((_Run r) => r.sha == at);
      if (its.isNotEmpty && its.every((_Run r) => r.over && r.green)) {
        await gh(<String>[
          'api',
          '-X',
          'DELETE',
          'repos/$repo/git/refs/tags/$name',
        ]);
      }
    }
    if (!there) {
      await gh(<String>[
        'api',
        '-X',
        'POST',
        'repos/$repo/git/refs',
        '-f',
        'ref=refs/tags/$ref',
        '-f',
        'sha=$sha',
      ]);
    }
  }

  final Map<String, _Run> started = <String, _Run>{};
  final List<String> asked = <String>[];
  String? wrong;
  for (final String w in kCloudReleaseWorkflows) {
    // Counted before it is known: a call that was cut off may have done it.
    asked.add(w);
    try {
      await gh(<String>[
        'workflow',
        'run',
        w,
        '--repo=$repo',
        '--ref=$ref',
        '-f',
        'channel=$channel',
      ]);
    } on Object catch (e) {
      wrong = '$w: $e';
      break;
    }
  }
  // The dispatch does not say which run it made; it shows up in a moment.
  for (int i = 0; i < 12 && started.length < asked.length; i++) {
    await sleep(const Duration(seconds: 5));
    for (final String w in asked) {
      if (started.containsKey(w)) continue;
      try {
        for (final _Run r in await dispatched(w)) {
          if (!before[w]!.contains(r.id)) started[w] = r;
        }
      } on Object catch (_) {
        // Asked again in a moment; one never seen is reported below.
      }
    }
  }
  if (started.length < kCloudReleaseWorkflows.length) {
    wrong ??= 'a run did not show up';
  }
  // Somebody merged in between: two commits would be two halves of a release,
  // or one that was not looked at above.
  if (started.values.any((_Run r) => r.sha != sha)) {
    wrong ??= 'develop moved on meanwhile';
  }
  if (wrong != null) {
    final List<String> left = <String>[];
    for (final _Run r in started.values) {
      try {
        await gh(<String>['run', 'cancel', '${r.id}', '--repo=$repo']);
      } on Object catch (_) {
        left.add(r.url);
      }
    }
    return (
      state: 'failed',
      note: <String>[
        '$wrong; ${started.length} run(s) started, '
            '${started.length - left.length} cancelled. Look at the Actions '
            'page before asking again: a run that goes on is published',
        for (final String url in left) 'NOT cancelled: $url',
      ].join('\n'),
    );
  }
  String cleared = '';
  if (clear != null) {
    try {
      final String said = (await clear()).trim();
      cleared = said.isEmpty ? 'no older run is in the way' : said;
    } on Object catch (e) {
      // The next sweep does it, in ten minutes.
      cleared = 'older runs are still in the way: $e';
    }
  }
  return (
    state: 'done',
    note: <String>[
      '$channel of $version is building from $sha and is published when its '
          'tests are green; nobody has to approve it',
      for (final _Run r in started.values) r.url,
      if (chosen.isNotEmpty) chosen,
      if (cleared.isNotEmpty) cleared,
    ].join('\n'),
  );
}
