// tests-for-changes: **
// 守卫：给 git 传输（fetch / pull / clone / push 以外的收数据命令）套超时，必须走
// tool/git_transfer.dart 的 runTransfer，或在结束它之后调 disk/git_leftovers.dart 的
// sweepEndedTransfer。直接 `timeout 90 git pull` 一类写法被杀时，git 把收到一半的包留在
// .git/objects/pack/tmp_pack_*、自己不删，每次一份（BUG-6948：六份 11.4 GB）。
//
// 判据按文本：shell / YAML / PowerShell 里同一条命令（续行并成一行）既有 timeout 又有 git
// 传输；Dart / JS / Python 里以 fetch / pull / clone 为 git 参数的那条语句带限时的词。
// 看不到的：超时包在别的函数里、参数是变量拼的（登记表里的 sched_cloud_box 就是前一种）。
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:test/test.dart';

const String _verbs = r'(?:fetch|pull|clone|submodule\s+update)';

final RegExp _shell = RegExp(
  r'(?:\bg?timeout\b(?:\s+(?:-\S+|\$?[\w{}:.-]+))*?\s+(?:"[^"]*/)?git"?\b'
  '[^|;&]*?\\s$_verbs\\b'
  r'|\bgit_fetch_commit\.sh\b.*\btimeout\b|\btimeout\b.*\bgit_fetch_commit\.sh\b)',
);

final RegExp _argument = RegExp(r'''['"](?:fetch|pull|clone)['"]''');
final RegExp _limit = RegExp(
  r'\b(?:timeout|timeoutSeconds|within|ceiling|deadline)\s*[:=(]',
  caseSensitive: false,
);

/// Files with such a statement, and why that is right.
const Map<String, String> _known = <String, String>{
  'tool/bug.dart': 'calls sweepEndedTransfer after it',
  'fushi/tool/sched/sched_cloud_box.dart':
      'part of the scheduler daemon: its bare mailboxes under the heavy state '
      'directory are swept by disk_room.dart (disk/room.dart _objectDirs)',
  'fushi/tool/sched/sched_session_queue.dart':
      'into a repository of its own in a directory made for one job, which is '
      'deleted whole when that ends (SessionQueue._answer)',
};

/// The statements of [text] in [file] that limit a git transfer themselves.
List<String> limitedTransfers(String file, String text) {
  if (RegExp(r'\.(sh|ya?ml|ps1|bash)$').hasMatch(file)) {
    return <String>[
      for (final String l in const LineSplitter().convert(
        text.replaceAll(RegExp(r'[\\`]\r?\n\s*'), ' '),
      ))
        if (!l.trimLeft().startsWith('#') && _shell.hasMatch(l)) l.trim(),
    ];
  }
  if (!RegExp(r'\.(dart|mjs|js|py)$').hasMatch(file)) return const <String>[];
  // Its statements: to a semicolon (Python: a call's closing line).
  final RegExp end = file.endsWith('.py')
      ? RegExp(r'\n\s*\n|\)\s*\n')
      : RegExp(r'\n\s*\n|;\s*\n');
  return <String>[
    for (final String s in text.split(end))
      for (final RegExpMatch m in _argument.allMatches(s))
        if (s.substring(math.max(0, s.lastIndexOf(_open, m.start)))
            case final String own
            when own.toLowerCase().contains('git') && _limit.hasMatch(own))
          own.trim(),
  ];
}

/// Where a block begins or ends: what is before is another statement's.
final RegExp _open = RegExp(r'[{}]\s*\n');

void main() {
  test('what counts as limiting a transfer', () {
    bool red(String file, String text) =>
        limitedTransfers(file, text).isNotEmpty;
    for (final String l in <String>[
      r'if ! timeout 90 git -C "$root" pull --quiet --ff-only; then',
      'timeout --kill-after=5 60 git fetch origin',
      'timeout 60 \\\n  git clone "\$url" x',
      r'gtimeout $n git fetch',
      'timeout 90 bash tool/git_fetch_commit.sh origin main',
    ]) {
      expect(red('a.sh', l), isTrue, reason: l);
    }
    expect(red('a.sh', 'git fetch origin'), isFalse);
    expect(red('a.sh', '# timeout 90 git pull was wrong'), isFalse);
    expect(red('a.sh', 'timeout 90 git status'), isFalse);
    expect(red('a.sh', 'timeout 9 make; git fetch'), isFalse);
    expect(
      red('a.dart', "\n\nawait runGit(<String>['fetch'], timeout: t);\n"),
      isTrue,
    );
    expect(
      red('a.mjs', "\n\nexecFileSync('git', ['pull'], { timeout: 9 });\n"),
      isTrue,
    );
    expect(
      red('a.py', "\n\nsubprocess.run(['git', 'fetch'], timeout=9)\n"),
      isTrue,
    );
    expect(red('a.dart', "\n\ngit(<String>['fetch']);\n"), isFalse);
  });

  test('only the shared entry limits a git transfer', () {
    final ProcessResult r = Process.runSync('git', <String>[
      'ls-files',
    ], workingDirectory: '..');
    expect(r.exitCode, 0, reason: '${r.stderr}');
    final Map<String, List<String>> found = <String, List<String>>{};
    int seen = 0;
    for (final String f in const LineSplitter().convert('${r.stdout}')) {
      if (!RegExp(r'\.(sh|ya?ml|ps1|bash|dart|mjs|js|py)$').hasMatch(f) ||
          RegExp(
            r'third_party/|_external/|^docs/|/assets/|/lib/|(^|/)test/|_test\.|\.test\.',
          ).hasMatch(f)) {
        continue;
      }
      seen++;
      final File file = File('../$f');
      if (!file.existsSync()) continue;
      final List<String> bad = limitedTransfers(
        f,
        utf8.decode(file.readAsBytesSync(), allowMalformed: true),
      );
      if (bad.isNotEmpty) found[f] = bad;
    }
    expect(seen, greaterThan(200));
    expect(
      <String, List<String>>{
        for (final MapEntry<String, List<String>> e in found.entries)
          if (!_known.containsKey(e.key)) e.key: e.value,
      },
      isEmpty,
      reason:
          'a transfer that is killed leaves what it had received: run it '
          'through runTransfer (fushi/tool/git_transfer.dart)',
    );
    expect(
      _known.keys.where((String f) => !found.containsKey(f)),
      isEmpty,
      reason: 'no longer limits one: remove it',
    );
    expect(
      File('../tool/bug.dart').readAsStringSync(),
      contains('await sweepEndedTransfer('),
    );
  });
}
