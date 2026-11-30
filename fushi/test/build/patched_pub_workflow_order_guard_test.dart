import 'dart:io';

import 'package:test/test.dart';

/// 根 pubspec 用 path override 把打过补丁的第三方包指到 `.dart_tool/fushi_patched/`
/// 下的链接，链接由 `bash ci/apply-patches.sh`（fushi/tool/patched_pub.dart）建。
/// 所以**任何**在 workspace 里跑的 pub get 之前都必须先跑它：缺了 pub get 直接报
/// 「找不到 pubspec.yaml」，跑在后面则是旧机制的顺序（补丁在 pub get 之后打进
/// 全局 pub cache）残留。这里逐个 CI job、逐个本地入口核对顺序。
void main() {
  /// 测试 cwd 恒为 `fushi/`。
  final String root = Directory.current.parent.path;

  String read(String rel) =>
      File('$root/$rel').readAsStringSync().replaceAll('\r\n', '\n');

  test('解析器自检：同 job 先 apply 后 pub get 算对，反过来、缺失都算错', () {
    const String wf = '''
jobs:
  good:
    runs-on: x
    steps:
      - uses: actions/checkout@v4
      - name: patches
        run: bash ci/apply-patches.sh
      - name: get
        working-directory: fushi
        run: flutter pub get
  bundle:
    runs-on: x
    steps:
      - run: bash packages/fushi_server/tool/build_linux_bundle.sh prepare
      - run: |
          cd packages/fushi_p2p
          dart pub get
  late:
    runs-on: x
    steps:
      # bash ci/apply-patches.sh in a comment does not count
      - run: flutter pub get
      - run: bash ci/apply-patches.sh
  missing:
    runs-on: x
    steps:
      - run: |
          dart pub get
          dart test
  standalone:
    runs-on: x
    steps:
      - run: bash tool/pub_get_standalone.sh --enforce-lockfile
''';
    expect(jobsMissingPatchesBeforePubGet(wf), <String>['late', 'missing']);
  });

  test('每个 CI job：workspace 里第一次 pub get 之前先跑 ci/apply-patches.sh', () {
    final Directory dir = Directory('$root/.github/workflows');
    final List<String> bad = <String>[];
    int jobsWithPubGet = 0;
    for (final File f in dir.listSync().whereType<File>().where(
      (File f) => f.path.endsWith('.yml'),
    )) {
      final String text = f.readAsStringSync().replaceAll('\r\n', '\n');
      final String name = f.path.replaceAll(r'\', '/').split('/').last;
      jobsWithPubGet += _jobs(text).values.where(_hasWorkspacePubGet).length;
      for (final String job in jobsMissingPatchesBeforePubGet(text)) {
        bad.add('$name/$job');
      }
    }
    expect(jobsWithPubGet, greaterThan(10), reason: '扫描面空了，这条守卫等于没跑');
    expect(
      bad,
      isEmpty,
      reason:
          '这些 job 在 ci/apply-patches.sh 之前（或根本没跑它）就做了 workspace 的 pub get：\n'
          '${bad.join('\n')}\n'
          '在第一个 pub get 之前加一步 `bash ci/apply-patches.sh`。',
    );
  });

  test(
    '本地入口：bootstrap.sh / bootstrap.ps1 / dist prepare / melos / server bundle',
    () {
      void ordered(String where, String text, String first, String then) {
        final int a = text.indexOf(first);
        final int b = text.indexOf(then);
        expect(a, greaterThanOrEqualTo(0), reason: '$where 找不到 $first');
        expect(b, greaterThan(a), reason: '$where 必须先 $first 再 $then');
      }

      ordered(
        'tool/bootstrap.sh',
        _code(read('tool/bootstrap.sh')),
        'bash ci/apply-patches.sh',
        'flutter pub get',
      );
      ordered(
        'tool/bootstrap.ps1',
        _code(read('tool/bootstrap.ps1')),
        'ci/apply-patches.sh',
        r'& $flutter pub get',
      );
      ordered(
        'fushi/tool/dist_test/worker_prepare.sh',
        _code(read('fushi/tool/dist_test/worker_prepare.sh')),
        'bash ci/apply-patches.sh',
        'flutter pub get',
      );
      final String prepare = read('fushi/tool/dist_test/worker_prepare.sh');
      expect(
        prepare,
        contains('fushi/tool/patched_pub.dart | git hash-object'),
        reason: 'pub.key 要随补丁机制本身变',
      );
      final String bundle = _code(
        read('packages/fushi_server/tool/build_linux_bundle.sh'),
      );
      final int prep = bundle.indexOf('cmd_prepare()');
      ordered(
        'build_linux_bundle.sh cmd_prepare',
        bundle.substring(prep),
        'bash ci/apply-patches.sh',
        'flutter pub get',
      );
      final String pubspec = _code(read('pubspec.yaml'));
      final int pre = pubspec.indexOf('pre: |');
      final int post = pubspec.indexOf('post: |');
      expect(pre, greaterThan(0), reason: 'melos bootstrap 缺 pre 钩子');
      expect(
        pubspec.substring(pre, post),
        contains('bash ci/apply-patches.sh'),
        reason: 'melos bootstrap 在 pub get 之前（pre 钩子）备补丁包',
      );
      expect(pubspec.substring(post), isNot(contains('apply-patches')));
    },
  );
}

String _code(String text) => text
    .split('\n')
    .where((String l) => !l.trimLeft().startsWith('#'))
    .join('\n');

final RegExp _pubGet = RegExp(r'\b(flutter|dart) pub get\b');
final RegExp _patches = RegExp(
  r'ci/apply-patches\.sh|build_linux_bundle\.sh prepare|build_windows_bundle\.ps1 prepare',
);

bool _hasWorkspacePubGet(List<String> steps) =>
    steps.any((String s) => _pubGet.hasMatch(s));

/// Jobs of [workflow] whose first workspace pub get is not preceded by
/// ci/apply-patches.sh (an earlier step, or earlier in the same step).
List<String> jobsMissingPatchesBeforePubGet(String workflow) {
  final List<String> bad = <String>[];
  _jobs(workflow).forEach((String job, List<String> steps) {
    bool patched = false;
    for (final String step in steps) {
      final int get = _pubGet.firstMatch(step)?.start ?? -1;
      final int apply = _patches.firstMatch(step)?.start ?? -1;
      if (get >= 0 && !patched && (apply < 0 || apply > get)) {
        bad.add(job);
        break;
      }
      if (apply >= 0) patched = true;
    }
  });
  return bad;
}

/// `jobs:` of a workflow: job id -> its steps' text without comment lines.
Map<String, List<String>> _jobs(String workflow) {
  final List<String> lines = workflow.split('\n');
  final Map<String, List<String>> jobs = <String, List<String>>{};
  bool inJobs = false;
  String? job;
  bool inSteps = false;
  int? stepIndent;
  for (final String line in lines) {
    if (line.trimLeft().startsWith('#')) continue;
    if (RegExp(r'^jobs:\s*$').hasMatch(line)) {
      inJobs = true;
      continue;
    }
    if (!inJobs) continue;
    if (RegExp(r'^\S').hasMatch(line)) {
      inJobs = false;
      continue;
    }
    final RegExpMatch? j = RegExp(r'^  ([A-Za-z0-9_-]+):\s*$').firstMatch(line);
    if (j != null) {
      job = j.group(1);
      jobs[job!] = <String>[];
      inSteps = false;
      stepIndent = null;
      continue;
    }
    if (job == null) continue;
    if (RegExp(r'^    [A-Za-z-]+:').hasMatch(line)) {
      // A job-level key (runs-on:, needs:, steps:, ...).
      inSteps = RegExp(r'^    steps:\s*$').hasMatch(line);
      continue;
    }
    if (!inSteps) continue;
    final RegExpMatch? item = RegExp(r'^(\s*)- ').firstMatch(line);
    if (item != null) {
      final int indent = item.group(1)!.length;
      stepIndent ??= indent;
      if (indent == stepIndent) {
        jobs[job]!.add(line);
        continue;
      }
    }
    if (jobs[job]!.isNotEmpty) {
      jobs[job]![jobs[job]!.length - 1] += '\n$line';
    }
  }
  return jobs;
}
