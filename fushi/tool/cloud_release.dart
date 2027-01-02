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
// `develop` but the earliest commit there that has all of them and whose tests
// are not known to be red, compiled for the release when its packages are not
// built yet. A later one that could go out without compiling carries changes
// nobody asked for, so it is only mentioned, with those; naming it takes it.
// Nothing named: a beta is the tip; a formal release is the beta that was tried
// out, whose packages it takes over, and the tip only when there is none.

//
// Before anything is started the analysis and the guards of that commit have
// to be green ([cloudRelease]'s `check`, local_gate.dart --release-static):
// the release itself says so half an hour later, after compiling for nothing.

import 'dart:convert';

/// The channels somebody has to start. Not `debug`: every merge publishes it.
const Set<String> kCloudReleaseChannels = <String>{'beta', 'formal'};

/// Lets merges publish debug builds again, once a formal release proved good.
const String kCloudReleaseResumeDebug = 'resume-debug';

/// The repository variable both workflows read: no debug builds while `true`
/// (docs/agent/release.md). A beta sets it, so that debug users, who are offered
/// the newest build of any channel, stay on that beta until the formal release.
const String kPauseDebugVariable = 'FUSHI_PAUSE_DEBUG_RELEASE';

Future<bool> _debugPaused(
  String repo,
  Future<String> Function(List<String> args) gh,
) async {
  // A list, not the one by its name: that one is an error when missing. GitHub
  // gives 30 at most at a time.
  for (int page = 1; ; page++) {
    final Object? got = jsonDecode(
      await gh(<String>[
        'api',
        'repos/$repo/actions/variables?per_page=30&page=$page',
      ]),
    );
    final List<Object?> some =
        (got! as Map<Object?, Object?>)['variables']! as List<Object?>;
    for (final Object? v in some) {
      if ((v! as Map<Object?, Object?>)['name'] == kPauseDebugVariable) {
        return '${(v as Map<Object?, Object?>)['value']}'.toLowerCase() ==
            'true';
      }
    }
    if (some.length < 30) return false;
  }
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

/// Android, and the desktop and Apple packages: one release is both. Each with
/// its job that publishes.
const Map<String, String> _kPublishes = <String, String>{
  'release.yml': 'publish-android',
  'release-desktop.yml': 'publish',
};

final List<String> kCloudReleaseWorkflows = _kPublishes.keys.toList();

/// A pull request number or a commit of the repository.
final RegExp kCloudReleaseNeed = RegExp(r'^(#?[1-9]\d{0,6}|[0-9a-f]{7,40})$');

/// The tags a release of a commit that is not the tip is dispatched on.
const String _kShip = 'ship-';

/// How far back from the tip a wanted change is looked for.
const int _kLine = 400;

/// How many commits from the first possible one on are looked at, each of them
/// several questions to GitHub.
const int kCloudReleaseLook = 20;

/// What is known of a commit: may it be published (`passed`), not at all
/// (`red`), or is it not known yet (`open`); why a release of this channel has
/// to compile it, empty when it is built (tool/release_promote.py ready).
typedef CloudReleaseState = ({String gate, String packages});

typedef _Run = ({int id, String sha, String url, bool over});

/// What is asked of a checkout whose `origin` is the repository. Each is one
/// git command; one that fails throws.
abstract interface class CloudReleaseGit {
  /// The newest [most] commits of `develop` as it is now, newest first, each
  /// what it was after one merge.
  Future<List<String>> develop(int most);

  /// The full name of [commit], null when it is not here.
  Future<String?> full(String commit);

  /// [a] is [b] or in its history.
  Future<bool> within(String a, String b);

  /// `<commit> <subject>` of the merges after [from] up to [to], newest first.
  Future<List<String>> merges(String from, String to);
}

/// The commit to release, or why none.
typedef _Pick = ({String? sha, String note});

/// A release that went out; [at] is its version, and its sequence for a beta.
typedef _Out = ({String tag, String sha, List<int> at});

/// -1, 0 or 1. Only the numbers both have count.
int _compare(List<int> a, List<int> b) {
  for (int i = 0; i < a.length && i < b.length; i++) {
    if (a[i] != b[i]) return a[i].compareTo(b[i]);
  }
  return 0;
}

/// The releases of [channel], newest first.
Future<List<_Out>> _released(
  String channel,
  Future<Object?> Function(String path) api,
) async {
  final RegExp mine = RegExp(
    channel == 'formal'
        ? r'^refs/tags/v(\d+)\.(\d+)\.(\d+)$'
        : r'^refs/tags/v(\d+)\.(\d+)\.(\d+)-beta\.(\d+)$',
  );
  return <_Out>[
    for (final Object? t
        in (await api('git/matching-refs/tags/v'))! as List<Object?>)
      if (mine.firstMatch((t! as Map)['ref']! as String)
          case final RegExpMatch m)
        (
          tag: m[0]!.substring('refs/tags/'.length),
          sha: ((t as Map)['object']! as Map)['sha']! as String,
          at: <int>[for (int g = 1; g <= m.groupCount; g++) int.parse(m[g]!)],
        ),
  ]..sort((_Out a, _Out b) => _compare(b.at, a.at));
}

/// A line of [CloudReleaseGit.merges] for the note.
String _brief(String l) =>
    '  ${l.substring(0, 9)} ${l.substring(l.indexOf(' ') + 1)}';

/// The workflows that did not publish a beta of [sha], which has the tag of one.
/// The tag alone says that one of them did.
Future<List<String>> _unpublished(
  String sha,
  Future<Object?> Function(String path) api,
) async {
  Future<bool> published(String workflow) async {
    final Object? got = await api(
      'actions/workflows/$workflow/runs'
      '?event=workflow_dispatch&head_sha=$sha&per_page=30',
    );
    for (final Object? r in (got! as Map)['workflow_runs']! as List<Object?>) {
      // Betas from before the runs had such titles count as well.
      if ((r! as Map)['head_sha'] != sha ||
          (r as Map)['display_title'] == 'Release formal') {
        continue;
      }
      final Object? jobs = await api(
        'actions/runs/${r['id']}/jobs?per_page=100',
      );
      if (((jobs! as Map)['jobs']! as List<Object?>).any(
        (Object? j) =>
            (j! as Map)['name'] == _kPublishes[workflow] &&
            (j as Map)['conclusion'] == 'success',
      )) {
        return true;
      }
    }
    return false;
  }

  return <String>[
    for (final String w in kCloudReleaseWorkflows)
      if (!await published(w)) w,
  ];
}

/// The commit of the newest beta, for the formal release that follows it: that
/// is what people tried out. Null when a formal release followed it already.
Future<_Pick?> _tried({
  required Future<Object?> Function(String path) api,
  required Future<String?> Function(String sha) versionAt,
  required CloudReleaseGit? git,
  required Future<CloudReleaseState> Function(String sha)? stateOf,
}) async {
  final _Out? beta = (await _released('beta', api)).firstOrNull;
  if (beta == null ||
      (await _released(
        'formal',
        api,
      )).any((_Out f) => _compare(f.at, beta.at) >= 0)) {
    return null;
  }
  final String tip = (await git!.develop(1)).first;
  if (!await git.within(beta.sha, tip)) {
    return (
      sha: null,
      note: '${beta.tag} is not on develop: name what the release must have',
    );
  }
  final String? version = await versionAt(tip);
  if (version != beta.at.take(3).join('.')) {
    return (
      sha: null,
      note:
          'the newest beta is ${beta.tag}, but develop is at $version: name '
          'the commit to release',
    );
  }
  final List<String> missing = await _unpublished(beta.sha, api);
  if (missing.isNotEmpty) {
    return (
      sha: null,
      note:
          '${beta.tag} is not out on every platform: ${missing.join(' and ')} '
          'did not publish it. Finish it (re-run its failed jobs) or name the '
          'commit to release',
    );
  }
  final CloudReleaseState state = await stateOf!(beta.sha);
  final List<String> later = await git.merges(beta.sha, tip);
  return (
    sha: beta.sha,
    note: <String>[
      'chosen: ${beta.sha}, the commit of ${beta.tag}, which was tried out; '
          '${state.packages.isEmpty ? 'its packages are released, nothing is compiled again' : 'it is compiled again: ${state.packages}'}',
      'on develop since and not in it: '
          '${later.isEmpty ? 'nothing' : later.length}',
      ...later.take(60).map(_brief),
      if (later.length > 60) '  and ${later.length - 60} more',
    ].join('\n'),
  );
}

/// The earliest commit of `develop` with all of [needs].
Future<_Pick> _pick({
  required String repo,
  required String channel,
  required List<String> needs,
  required Future<Object?> Function(String path) api,
  required CloudReleaseGit git,
  required Future<CloudReleaseState> Function(String sha) stateOf,
}) async {
  // Oldest first.
  final List<String> line = (await git.develop(_kLine)).reversed.toList();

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
    final String? full = await git.full(sha);
    if (full == null || !await git.within(full, line.last)) {
      return (sha: null, note: '$need is not on develop');
    }
    int low = 0;
    int high = line.length - 1;
    while (low < high) {
      final int middle = (low + high) ~/ 2;
      if (await git.within(full, line[middle])) {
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
  int? quick;
  for (
    int i = first;
    i < line.length && i < first + kCloudReleaseLook && quick == null;
    i++
  ) {
    try {
      states.add(await stateOf(line[i]));
    } on Object {
      // Past the choice this only looks for a hint; a release is not worth it.
      if (at == null) rethrow;
      break;
    }
    if (states.last.gate != 'red') at ??= i;
    if (states.last.gate == 'passed' && states.last.packages.isEmpty) quick = i;
  }
  if (at == null) {
    return (
      sha: null,
      note:
          'the tests are red on every commit of develop that has all of '
          '${needs.join(', ')}'
          '${first + states.length < line.length ? ' (the first ${states.length} were looked at)' : ''}'
          ': repair develop first',
    );
  }
  final bool built = at == quick;
  final String sha = line[at];

  String? before;
  String? since;
  for (final _Out r in (await _released(channel, api)).take(15)) {
    if (await git.within(sha, r.sha)) {
      return (
        sha: null,
        note: '${needs.join(', ')} went out already: ${r.tag} has it',
      );
    }
    if (before == null && await git.within(r.sha, sha)) {
      before = r.sha;
      since = r.tag;
    }
  }

  final List<String> asked = <String>[for (final int i in wanted) line[i]];
  final List<String> more = <String>[
    for (final String l in await git.merges(before ?? line[first], sha))
      if (!asked.any(l.startsWith)) _brief(l),
  ];
  final List<String> later = <String>[
    if (quick != null && !built)
      for (final String l in await git.merges(sha, line[quick])) _brief(l),
  ];
  return (
    sha: sha,
    note: <String>[
      'chosen: $sha, the earliest commit of develop with ${needs.join(', ')} '
          'whose tests are not red; '
          '${built ? 'it passed the gate and is built: nothing is compiled again' : 'it is compiled for this release'}'
          '${at == first ? '' : ' (${at - first} merge(s) later than needed)'}',
      if (!built) 'not built as it is: ${states[at - first].packages}',
      'not asked for but in it, since ${since ?? 'the changes asked for'}: '
          '${more.isEmpty ? 'nothing' : more.length}',
      ...more.take(60),
      if (more.length > 60) '  and ${more.length - 60} more',
      if (quick != null && !built) ...<String>[
        'faster, not taken: ${line[quick]} passed the gate and is built, but '
            'has ${later.length} more merge(s). To release that one, cancel '
            'this release and ask again with its commit:',
        ...later,
      ],
    ].join('\n'),
  );
}

/// Dispatches [channel] of both workflows on `develop` of [repo] and says
/// which runs came of it; a beta pauses the debug channel first. Or, for
/// [kCloudReleaseResumeDebug], only ends that pause. [needs]: see the head of
/// this file; [git] and [stateOf] are asked only for them and for what a formal
/// release follows. [gh] throws when GitHub refuses. [clear] takes away the
/// older runs that hold the machines this release waits for (tool/ci_queue.mjs
/// sweep) and says what it did. [check]: why the commit must not be released,
/// with what is red, or null when its analysis and guards are green; it may take
/// a while.
Future<({String state, String note})> cloudRelease({
  required String repo,
  required String channel,
  required Future<String> Function(List<String> args) gh,
  List<String> needs = const <String>[],
  CloudReleaseGit? git,
  Future<CloudReleaseState> Function(String sha)? stateOf,
  required Future<String?> Function(String sha) check,
  Future<String> Function()? clear,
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

  Future<String?> versionAt(String sha) async => RegExp(
    r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)',
    multiLine: true,
  ).firstMatch(await raw('fushi/pubspec.yaml', sha))?[1];

  _Pick? pick;
  if (needs.isNotEmpty) {
    pick = await _pick(
      repo: repo,
      channel: channel,
      needs: needs,
      api: api,
      git: git!,
      stateOf: stateOf!,
    );
  } else if (channel == 'formal') {
    pick = await _tried(
      api: api,
      versionAt: versionAt,
      git: git,
      stateOf: stateOf,
    );
  }
  if (pick != null && pick.sha == null) {
    return (state: 'refused', note: pick.note);
  }
  final String sha =
      pick?.sha ??
      ((await api('commits/develop'))! as Map<Object?, Object?>)['sha']!
          as String;
  final String? version = await versionAt(sha);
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
  }
  // The notes are read from the commit that is built, and the formal release
  // is the commit of a beta: a beta without them would leave it without.
  final String file = 'docs/release-notes/$version.md';
  Future<Object?> notesAt(String ref) async {
    for (final Object? f
        in (await api('contents/docs/release-notes?ref=$ref'))!
            as List<Object?>) {
      if ((f! as Map)['name'] == '$version.md') return (f as Map)['sha'];
    }
    return null;
  }

  final Object? notes = await notesAt(sha);
  final Object? newer = channel == 'formal' && pick != null
      ? await notesAt('develop')
      : null;
  if (newer != null && newer != notes) {
    return (
      state: 'refused',
      note:
          '$file ${notes == null ? 'is not in' : 'on develop is not the one in'} '
          '$sha, and a release shows the one it is built from. Release another '
          'beta and then that one, or name the newest commit of develop to '
          'release what nobody tried out',
    );
  }
  if (notes == null) {
    return (
      state: 'refused',
      note:
          '$file is not in $sha: the notes are read when the build starts'
          '${channel == 'beta' ? ', and the formal release is the commit of this beta' : ''}',
    );
  }

  Future<String?> underWay() async {
    for (final String w in kCloudReleaseWorkflows) {
      for (final _Run r in await dispatched(w)) {
        if (r.sha == sha && !r.over) return r.url;
      }
    }
    return null;
  }

  // Asked before the check as well: no need to run it for nothing.
  if (await underWay() case final String url) {
    return (
      state: 'refused',
      note: 'a release of $sha is under way already: $url',
    );
  }
  final String? no = await check(sha);
  if (no != null) {
    return (
      state: 'refused',
      note: '$sha is not released, nothing was started:\n$no',
    );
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

  // Nothing is refused from here on: what goes wrong takes the pause back.
  String? wrong;
  // A workflow is dispatched on a branch or a tag, not on a commit, and every
  // checkout of the run asks for that tag by name. tool/ci_queue.mjs deletes it
  // once no run of it is left unfinished, however they ended.
  // So is what was the tip before the check and is not any more.
  final bool tip =
      pick == null &&
      ((await api('commits/develop'))! as Map<Object?, Object?>)['sha'] == sha;
  final String ref = tip ? 'develop' : '$_kShip${sha.substring(0, 12)}';
  // Before the builds: a merge meanwhile would publish a newer debug build.
  final bool pauses = channel == 'beta' && !await _debugPaused(repo, gh);
  try {
    if (pauses) await _pauseDebug(repo, gh, paused: true);
    if (!tip &&
        !((await api('git/matching-refs/tags/$_kShip'))! as List<Object?>).any(
          (Object? t) => (t! as Map)['ref'] == 'refs/tags/$ref',
        )) {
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
  } on Object catch (e) {
    wrong = '$e';
  }

  final Map<String, _Run> started = <String, _Run>{};
  final List<String> asked = <String>[];
  for (final String w in wrong == null ? kCloudReleaseWorkflows : <String>[]) {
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
  String cleared = '';
  if (clear != null) {
    try {
      // Only what waits for a machine pushes others aside (STARVED_MS there).
      await sleep(const Duration(seconds: 90));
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
      if (channel == 'beta')
        'debug builds are paused until: release $kCloudReleaseResumeDebug',
      for (final _Run r in started.values) r.url,
      ?pick?.note,
      if (cleared.isNotEmpty) cleared,
    ].join('\n'),
  );
}
