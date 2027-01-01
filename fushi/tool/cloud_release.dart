// Starting a release for a cloud session (fushi-handoff release, in
// cloud_handoff.dart). The token of such a session has no Actions write
// access, so it cannot dispatch a workflow; the owner's machine does it.
//
// What it starts is published without anybody's approval once the release gate
// (docs/agent/release.md) is green, so it is both halves of one commit of
// `develop` or none: whatever was started when something goes wrong is
// cancelled. Only these two channels, no tag or title of the session's own.

import 'dart:convert';

/// The channels somebody has to start. Not `debug`: every merge publishes it.
const Set<String> kCloudReleaseChannels = <String>{'beta', 'formal'};

/// Lets merges publish debug builds again, once a formal release proved good.
const String kCloudReleaseResumeDebug = 'resume-debug';

/// What `fushi-handoff release` takes.
const Set<String> kCloudReleaseAsks = <String>{
  ...kCloudReleaseChannels,
  kCloudReleaseResumeDebug,
};

/// The repository variable both workflows read: no debug builds while `true`
/// (docs/agent/release.md). A beta sets it, so that debug users, who are offered
/// the newest build of any channel, stay on that beta until the formal release.
const String kPauseDebugVariable = 'FUSHI_PAUSE_DEBUG_RELEASE';

Future<bool> _debugPaused(
  String repo,
  Future<String> Function(List<String> args) gh,
) async {
  // A list, not the one by its name: that one is an error when missing.
  final Object? got = jsonDecode(
    await gh(<String>['api', 'repos/$repo/actions/variables?per_page=30']),
  );
  return ((got! as Map<Object?, Object?>)['variables']! as List<Object?>).any(
    (Object? v) =>
        (v! as Map<Object?, Object?>)['name'] == kPauseDebugVariable &&
        '${(v as Map<Object?, Object?>)['value']}'.toLowerCase() == 'true',
  );
}

Future<void> _pauseDebug(
  String repo,
  Future<String> Function(List<String> args) gh, {
  required bool paused,
}) => gh(<String>[
  'variable',
  'set',
  kPauseDebugVariable,
  '--body=$paused',
  '--repo=$repo',
]);

/// Android, and the desktop and Apple packages: one release is both.
const List<String> kCloudReleaseWorkflows = <String>[
  'release.yml',
  'release-desktop.yml',
];

typedef _Run = ({int id, String sha, String url, bool over});

/// Dispatches [channel] of both workflows on `develop` of [repo] and says
/// which runs came of it; a beta pauses the debug channel first. Or, for
/// [kCloudReleaseResumeDebug], only ends that pause. [gh] throws when GitHub
/// refuses.
Future<({String state, String note})> cloudRelease({
  required String repo,
  required String channel,
  required Future<String> Function(List<String> args) gh,
  Future<void> Function(Duration d) sleep = Future<void>.delayed,
}) async {
  if (channel == kCloudReleaseResumeDebug) {
    await _pauseDebug(repo, gh, paused: false);
    return (
      state: 'done',
      note: 'debug builds are published again, from the next merge on',
    );
  }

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
          ),
    ];
  }

  final String sha =
      ((await api('commits/develop'))! as Map<Object?, Object?>)['sha']!
          as String;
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
            'docs/release-notes/$version.md is not on develop: the notes are '
            'read when the build starts, not when it is approved',
      );
    }
  }

  final Map<String, Set<int>> before = <String, Set<int>>{};
  for (final String w in kCloudReleaseWorkflows) {
    final List<_Run> runs = await dispatched(w);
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

  // Before the builds: a merge meanwhile would publish a newer debug build.
  final bool pauses = channel == 'beta' && !await _debugPaused(repo, gh);
  if (pauses) await _pauseDebug(repo, gh, paused: true);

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
        '--ref=develop',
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
    // No beta, no pause; but one that goes on still needs it.
    String? stillPaused;
    if (pauses) {
      stillPaused =
          'debug builds stay paused (release $kCloudReleaseResumeDebug ends it)';
      if (left.isEmpty && started.length == asked.length) {
        try {
          await _pauseDebug(repo, gh, paused: false);
          stillPaused = null;
        } on Object catch (_) {
          // Said below.
        }
      }
    }
    return (
      state: 'failed',
      note: <String>[
        '$wrong; ${started.length} run(s) started, '
            '${started.length - left.length} cancelled. Look at the Actions '
            'page before asking again: a run that goes on is published',
        for (final String url in left) 'NOT cancelled: $url',
        ?stillPaused,
      ].join('\n'),
    );
  }
  return (
    state: 'done',
    note: <String>[
      '$channel of $version is building from $sha and is published when its '
          'tests are green; nobody has to approve it',
      if (channel == 'beta')
        'debug builds are paused until: release $kCloudReleaseResumeDebug',
      for (final _Run r in started.values) r.url,
    ].join('\n'),
  );
}
