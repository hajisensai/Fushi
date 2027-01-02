// tests-for-changes: tool/**/*.sh
// tests-for-changes: fushi/tool/**/*.sh
// tests-for-changes: native/**/*.sh
// tests-for-changes: packages/fushi_server/**/*.sh
//
// 守卫（Issue #6334）：仓库里的 `.sh` 脚本与脚本守卫在 macOS 自带 `/bin/bash`（3.2）
// 与 BSD coreutils（`date` / `install`）下必须可移植，不能只在 Linux（bash 5 + GNU）绿。
//
// 真实必红的根因：
// 1. bash 3.2 在 `set -u` 下展开空数组（`extra=()` 后直接 `"${extra[@]}"`）会报
//    `extra[@]: unbound variable`（bash 4.4+ 才放宽）；必须写成
//    `${arr[@]+"${arr[@]}"}` 或在展开前用 `${#arr[@]}` 判空。
// 2. macOS BSD `date` 没有 GNU `date -d` / `--date`，会报 `date: illegal option -- d`；
//    工具脚本必须做 GNU / BSD 能力分派（如 `date --version` 判 GNU，否则走 BSD `-v` / `-j -f`）。
// 3. macOS BSD `install` 没有 GNU `install -D` 自动建父目录语义；改用
//    `mkdir -p <dir> && install -m<mode> <src> <dst>`。
// 4. bash 3.2 没有 `mapfile` / `readarray`，也没有关联数组（`declare -A`）；改用
//    `while IFS= read -r line; do arr+=("$line"); done < <(...)`。

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// 第三方原样 vendored 的上游源码，不在本仓维护。
const List<String> _vendoredUpstreamPrefixes = <String>[
  'native/fushidicts/fushidicts_external/',
];

final RegExp _setURe = RegExp(
  r'^\s*set\s+(?:-[A-Za-z]*u[A-Za-z]*\b|-o\s+nounset\b)',
  multiLine: true,
);

final RegExp _emptyArrayInitRe = RegExp(
  r'(?:^|[;\s])(?:local(?:\s+-a)?\s+|declare\s+-a\s+)?([A-Za-z_][A-Za-z0-9_]*)=\(\s*\)',
  multiLine: true,
);

final RegExp _gnuDateRe = RegExp(
  r'\bdate\b[^\n]*(?:\s-[A-Za-z]*d[A-Za-z]*\b|\s--date(?:=|\s))',
);
final RegExp _gnuDateProbeRe = RegExp(r'\bdate\s+--version\b');
final RegExp _bsdDateFallbackRe = RegExp(
  r'\bdate\b[^\n]*(?:\s-[A-Za-z]*v|\s-[A-Za-z]*j\b)',
);
final RegExp _gnuInstallDRe = RegExp(
  r'\binstall\b[^\n]*\s-[A-Za-z]*D[A-Za-z0-9]*\b',
);

final RegExp _bash4OnlyRe = RegExp(
  r'(?:^|[;&|({]|\b(?:then|do|else)\b)\s*'
  r'(?:mapfile|readarray|(?:declare|local|typeset)\s+-[a-zA-Z]*A[a-zA-Z]*)\s',
  multiLine: true,
);

/// 剥掉整行注释，保留原始行号（行内 `#` 可能是 `${#arr[@]}` 或参数去前缀，不盲剥）。
String _stripCommentLines(String text) => text
    .replaceAll('\r\n', '\n')
    .split('\n')
    .map((String line) => line.trimLeft().startsWith('#') ? '' : line)
    .join('\n');

int _lineOf(String text, int offset) =>
    '\n'.allMatches(text.substring(0, offset)).length + 1;

List<String> _bareEmptyArrayOffenders(String text, String label) {
  final String code = _stripCommentLines(text);
  if (!_setURe.hasMatch(code)) return const <String>[];

  final Map<String, List<int>> initsByName = <String, List<int>>{};
  for (final RegExpMatch init in _emptyArrayInitRe.allMatches(code)) {
    final String name = init.group(1)!;
    initsByName.putIfAbsent(name, () => <int>[]).add(init.end);
  }

  final List<String> hits = <String>[];
  for (final MapEntry<String, List<int>> entry in initsByName.entries) {
    final String name = entry.key;
    final List<int> initEnds = entry.value;
    // 匹配裸 `"${name[@]}"` 或 `${name[@]}`；排除 `${name[@]+"${name[@]}"}`（前有 `+`）、
    // `${#name[@]}` / `${!name[@]}`（前有 `#`/`!`）和切片。
    final RegExp bareExpand = RegExp(
      '(?<!\\+)"\\\$\\{$name\\[@\\]\\}"|(?<!["+])\\\$\\{$name\\[@\\]\\}',
    );
    final RegExp lengthCheck = RegExp('\\\$\\{#$name\\[@\\]\\}');

    for (final RegExpMatch use in bareExpand.allMatches(code)) {
      int? lastInitEnd;
      for (final int end in initEnds) {
        if (end <= use.start) {
          lastInitEnd = end;
        } else {
          break;
        }
      }
      if (lastInitEnd == null) continue;
      final String between = code.substring(lastInitEnd, use.start);
      if (!lengthCheck.hasMatch(between)) {
        final int line = _lineOf(code, use.start);
        hits.add(
          '$label:$line: 数组 `$name=()` 在 set -u 下未经判空就裸展开 '
          '`"\${$name[@]}"`（macOS bash 3.2 会报 `$name[@]: unbound variable`）；'
          '请改用 `\${$name[@]+"\${$name[@]}"}` 或先判 `\${#$name[@]}`',
        );
      }
    }
  }
  return hits;
}

List<String> _gnuOnlyDateOffenders(String text, String label) {
  final String code = _stripCommentLines(text);
  final List<RegExpMatch> matches = _gnuDateRe.allMatches(code).toList();
  if (matches.isEmpty) return const <String>[];
  // 有明确的 GNU `date --version` 探测且含 BSD `date` `-v`/`-j` 回退分支时放行。
  if (_gnuDateProbeRe.hasMatch(code) && _bsdDateFallbackRe.hasMatch(code)) {
    return const <String>[];
  }
  return <String>[
    for (final RegExpMatch m in matches)
      '$label:${_lineOf(code, m.start)}: 直接使用 GNU 专有 `date -d` / `--date`'
          '（macOS BSD date 会报 illegal option -- d）；请封装 GNU/BSD 分派 helper',
  ];
}

List<String> _gnuOnlyInstallDOffenders(String text, String label) {
  final String code = _stripCommentLines(text);
  return <String>[
    for (final RegExpMatch m in _gnuInstallDRe.allMatches(code))
      '$label:${_lineOf(code, m.start)}: 使用了 GNU 专有 `install -D`'
          '（macOS BSD install 不会自动建父目录）；请改为 `mkdir -p <dir> && install -m...`',
  ];
}

List<String> _bash4OnlyOffenders(String text, String label) {
  final String code = _stripCommentLines(text);
  return <String>[
    for (final RegExpMatch m in _bash4OnlyRe.allMatches(code))
      '$label:${_lineOf(code, m.end)}: 使用了 bash 4 才有的 '
          '`${m[0]!.trim()}`（macOS bash 3.2 会报 command not found / invalid option）；'
          '请改为 `while IFS= read -r line; do arr+=("\$line"); done < <(...)`',
  ];
}

List<String> _trackedShellScripts() {
  final ProcessResult r = Process.runSync(
    'git',
    <String>[
      'ls-files',
      '-z',
      '--',
      'tool/*.sh',
      'fushi/tool/*.sh',
      'native/*.sh',
      'packages/fushi_server/*.sh',
    ],
    workingDirectory: '..',
    stdoutEncoding: utf8,
  );
  expect(r.exitCode, 0, reason: 'git ls-files 失败：${r.stderr}');
  return (r.stdout as String)
      .split('\u0000')
      .where((String p) => p.isNotEmpty)
      .where(
        (String p) =>
            !_vendoredUpstreamPrefixes.any((String v) => p.startsWith(v)),
      )
      .toList();
}

void main() {
  test('判据自校验：空数组裸展开、GNU date -d、install -D 与 bash 4 内建都能准确抓住并放过安全写法', () {
    const String badArray = r'''
#!/usr/bin/env bash
set -euo pipefail
extra=()
xargs -0 dart format "${extra[@]}"
local -a anki_args=()
bash build.sh "${anki_args[@]}"
names=()
if [ "${#names[@]}" -gt 0 ]; then
  echo "${names[@]}"
fi
names=()
echo "${names[@]}"
''';
    const String goodArray = r'''
#!/usr/bin/env bash
set -euo pipefail
extra=()
xargs -0 dart format ${extra[@]+"${extra[@]}"}
items=()
if [ "${#items[@]}" -gt 0 ]; then
  printf '%s\n' "${items[@]}"
fi
# echo "${extra[@]}"
''';
    expect(_bareEmptyArrayOffenders(badArray, 'bad.sh'), hasLength(3));
    expect(_bareEmptyArrayOffenders(goodArray, 'good.sh'), isEmpty);

    const String badDate = r'''
#!/usr/bin/env bash
set -euo pipefail
cutoff="$(date -u -d "now - 8 minutes" +%Y-%m-%dT%H:%M:%SZ)"
other="$(date -u --date="2026-12-31T12:00:00Z" +%s)"
''';
    const String goodDate = r'''
#!/usr/bin/env bash
set -euo pipefail
if date --version >/dev/null 2>&1; then
  date -u -d "$base - ${mins} minutes" +%Y-%m-%dT%H:%M:%SZ
else
  date -u -j -v"-${mins}M" -f '%Y-%m-%dT%H:%M:%SZ' "$base" +%Y-%m-%dT%H:%M:%SZ
fi
''';
    expect(_gnuOnlyDateOffenders(badDate, 'bad_date.sh'), hasLength(2));
    expect(_gnuOnlyDateOffenders(goodDate, 'good_date.sh'), isEmpty);

    const String badInstall = r'''
#!/usr/bin/env bash
set -euo pipefail
install -Dm755 src/lib.so dst/dir/lib.so
''';
    const String goodInstall = r'''
#!/usr/bin/env bash
set -euo pipefail
mkdir -p dst/dir
install -m755 src/lib.so dst/dir/lib.so
''';
    expect(
      _gnuOnlyInstallDOffenders(badInstall, 'bad_install.sh'),
      hasLength(1),
    );
    expect(_gnuOnlyInstallDOffenders(goodInstall, 'good_install.sh'), isEmpty);

    const String badBash4 = r'''
#!/usr/bin/env bash
mapfile -t files < <(ls)
if true; then readarray -t more <<< "$text"; fi
declare -A seen=()
f() { local -A mine; }
''';
    const String goodBash4 = r'''
#!/usr/bin/env bash
# mapfile -t files
files=()
while IFS= read -r line; do files+=("$line"); done < <(ls)
declare -a list=()
f() { local -a mine=(); echo "no mapfile here"; }
''';
    expect(_bash4OnlyOffenders(badBash4, 'bad_bash4.sh'), hasLength(4));
    expect(_bash4OnlyOffenders(goodBash4, 'good_bash4.sh'), isEmpty);
  });

  test(
    'tool / fushi/tool / native / packages/fushi_server 下所有 .sh 兼容 macOS bash 3.2 与 BSD 工具',
    () {
      final List<String> scripts = _trackedShellScripts();
      // 规模哨兵：防 git pathspec 失效导致零扫描假绿。
      expect(scripts.length, greaterThan(120));
      expect(
        scripts,
        containsAll(<String>[
          'tool/dart_format.sh',
          'tool/linux/build_bundle.sh',
          'tool/cancel_superseded_runs.sh',
          'tool/rust_format.sh',
          'native/fushi_fsrs/build_linux_so.sh',
        ]),
      );

      final List<String> violations = <String>[];
      for (final String rel in scripts) {
        final File file = File('../$rel');
        if (!file.existsSync()) continue;
        final String text = file.readAsStringSync(
          encoding: const Utf8Codec(allowMalformed: true),
        );
        violations.addAll(_bareEmptyArrayOffenders(text, rel));
        violations.addAll(_bash4OnlyOffenders(text, rel));
        if (rel.startsWith('tool/')) {
          violations.addAll(_gnuOnlyDateOffenders(text, rel));
          violations.addAll(_gnuOnlyInstallDOffenders(text, rel));
        }
      }

      expect(violations, isEmpty, reason: violations.join('\n'));
    },
  );
}
