// tests-for-changes: **
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// 守卫（BUG-2804 / BUG-5627）：仓库里任何会被当 shell 执行的代码，`grep -q` 都不许做管道的读端。
///
/// 机制：`grep -q` 一命中就退出。若写端（`printf "$var"`、`nm`、`ldd`……）还没写完——输出一过
/// 64 KB 管道缓冲就会发生——写端收到 SIGPIPE（141）。在 `set -o pipefail` 下整条管道因此非零，
/// `if … | grep -q` 把「找到了」读成「没有」。命中位置越靠前越必然假红。
/// - 2026-09-29 release.yml 的「fushi_p2p 是否进 APK」校验（BUG-2804，`printf | grep -qx`）；
/// - 2026-11 iOS Xcode 构建阶段 check_native_libs.sh 的伞形库符号检查（BUG-5627 重演：旧守卫只扫
///   `.github/workflows`，落在构建阶段 `.sh` 里的同一写法没人看）。
///
/// 所以扫描面不按文件手列，而按「这段文本会不会被当 shell 跑」从 `git ls-files` 派生（见
/// [_shellSurfaces]），并用「凡开了 pipefail 的文件都必须落在扫描面里」反向校验扫描面没漏格式。
/// 不按「这个脚本开没开 pipefail」放行：pipefail 可经调用方 `bash -o pipefail`、`SHELLOPTS`、
/// `source` 继承，静态判不准；而正确写法在不开 pipefail 时同样正确。
///
/// 正确写法（grep 不读管道，就没有被 SIGPIPE 连坐的写端）：
/// - 变量：`grep -q PATTERN <<< "$var"`；
/// - 命令输出：`grep -q PATTERN < <(cmd …)`。
/// 不要改成 `| grep PATTERN >/dev/null`：GNU grep 发现 stdout 是 /dev/null 时同样首命中即退出。
final RegExp _grepQAsPipeReader = RegExp(
  // 单个 `|`（排除 `||`）后紧跟 grep/egrep/fgrep，且同一段命令里带 -q（含 -Fqx 这类组合）/ --quiet / --silent。
  r'''(?:^|[^|])\|(?!\|)\s*(?:command\s+)?[ef]?grep\b[^|;&]*?\s(?:-[A-Za-z]*q[A-Za-z]*|--quiet|--silent)(?=\s|$|;|\))''',
);

/// 第三方原样 vendored 的上游源码：不在本仓维护，也不在本仓 CI 的 pipefail 下跑。
const List<String> _vendoredUpstreamPrefixes = <String>[
  'native/fushidicts/fushidicts_external/',
  'third_party/m_extension_server/upstream_src/',
];

/// 一段会被当 shell 执行的文本，以及它在仓库里的出处。
class _ShellText {
  const _ShellText(this.label, this.text);
  final String label;
  final String text;
}

bool _isWorkflowOrAction(String path) {
  final bool yaml = path.endsWith('.yml') || path.endsWith('.yaml');
  if (!yaml) return false;
  if (path.startsWith('.github/workflows/')) return true;
  // composite action：.github/actions/<名>/action.yml 的 `run:` 同样由 Actions 的 bash（带 pipefail）执行。
  return path.startsWith('.github/actions/') &&
      (path.endsWith('/action.yml') || path.endsWith('/action.yaml'));
}

bool _isBuildHostWithInlineShell(String path) {
  final String name = path.split('/').last;
  return name == 'CMakeLists.txt' ||
      name.endsWith('.cmake') ||
      name.endsWith('.gradle') ||
      name.endsWith('.gradle.kts') ||
      name.startsWith('Dockerfile') ||
      name == 'Makefile' ||
      name.endsWith('.mk');
}

/// Xcode 工程里每个 Run Script 构建阶段的 `shellScript = "…";`，反转义成真正执行的脚本。
List<String> _pbxprojShellScripts(String pbxproj) {
  final RegExp shellScript = RegExp(r'shellScript = "((?:[^"\\]|\\.)*)";');
  return <String>[
    for (final RegExpMatch m in shellScript.allMatches(pbxproj))
      m.group(1)!.replaceAllMapped(RegExp(r'\\(.)'), (Match e) {
        final String c = e.group(1)!;
        return c == 'n' ? '\n' : (c == 't' ? '\t' : c);
      }),
  ];
}

/// 判断一个已入库文件是不是 shell 载体；是就返回其中会被执行的 shell 文本，不是返回 null。
List<_ShellText>? _shellTextsOf(String path, String Function() read) {
  final String name = path.split('/').last;
  if (name.endsWith('.sh') || name.endsWith('.bash')) {
    return <_ShellText>[_ShellText(path, read())];
  }
  if (_isWorkflowOrAction(path) || _isBuildHostWithInlineShell(path)) {
    return <_ShellText>[_ShellText(path, read())];
  }
  if (name.endsWith('.pbxproj')) {
    final List<String> scripts = _pbxprojShellScripts(read());
    return <_ShellText>[
      for (int i = 0; i < scripts.length; i++)
        _ShellText('$path[shellScript #${i + 1}]', scripts[i]),
    ];
  }
  if (!name.contains('.')) {
    // 无扩展名的可执行脚本（gradlew 一类）：看 shebang。
    final String text = read();
    final String firstLine = text.split('\n').first;
    if (RegExp(r'^#!.*\b(?:ba|z|k|da)?sh\b').hasMatch(firstLine)) {
      return <_ShellText>[_ShellText(path, text)];
    }
  }
  return null;
}

/// 把续行（行尾 `\` 或行尾 `|`）拼回一条逻辑命令，返回（起始行号, 逻辑行）。
List<(int, String)> _logicalLines(String text) {
  final List<String> lines = text.replaceAll('\r\n', '\n').split('\n');
  final List<(int, String)> out = <(int, String)>[];
  int i = 0;
  while (i < lines.length) {
    final int start = i + 1;
    String acc = lines[i];
    while (i + 1 < lines.length) {
      final String t = acc.trimRight();
      final bool continues =
          t.endsWith('\\') || (t.endsWith('|') && !t.endsWith('||'));
      if (!continues) break;
      i++;
      acc =
          '${t.endsWith('\\') ? t.substring(0, t.length - 1) : t} ${lines[i].trim()}';
    }
    out.add((start, acc));
    i++;
  }
  return out;
}

List<String> _offenders(String text, String label) {
  final List<String> hits = <String>[];
  for (final (int line, String code) in _logicalLines(text)) {
    if (code.trimLeft().startsWith('#')) continue;
    if (_grepQAsPipeReader.hasMatch(code)) {
      hits.add('$label:$line: ${code.trim()}');
    }
  }
  return hits;
}

List<String> _trackedFiles() {
  final ProcessResult r = Process.runSync(
    'git',
    <String>['ls-files', '-z'],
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

String _readRepoFile(String path) => File(
  '../$path',
).readAsStringSync(encoding: const Utf8Codec(allowMalformed: true));

/// 全部 shell 载体：path → 其中的 shell 文本。
Map<String, List<_ShellText>> _shellSurfaces(List<String> tracked) {
  final Map<String, List<_ShellText>> out = <String, List<_ShellText>>{};
  for (final String path in tracked) {
    if (!File('../$path').existsSync()) continue; // 已删未提交 / 子模块
    final List<_ShellText>? texts = _shellTextsOf(
      path,
      () => _readRepoFile(path),
    );
    if (texts != null) out[path] = texts;
  }
  return out;
}

void main() {
  test('判据自校验：抓得到违规写法，放过正确写法（合成语料）', () {
    const String bad = r'''
      if ! printf '%s\n' "$listing" | grep -qx "lib/$abi/libfushi_p2p.so"; then
      printf '%s' "${out}" | grep -q needle
      printf "%s\n" "$x" | grep -Eq 'a|b'
      echo "$status" | grep -q '"backend":"embedded"' || exit 1
      if ! ldd out/bin/x.dll | grep -qi '/mingw64/'; then
      if file "$candidate" | grep -q 'Mach-O'; then
      nm -gU "$lib" 2>/dev/null | awk '{print $3}' | grep -Fqx -- "$sym"
      if adb shell appops get x \
         | tr -d '\r' | grep -q "allow"; then
      if otool -L "$lib" |
         grep --quiet foo; then
''';
    const String good = r'''
      if ! grep -qx "lib/$abi/libfushi_p2p.so" <<< "$listing"; then
      if grep -q 'Mach-O' < <(file "$candidate"); then
      [ "$all" = true ] || grep -Eq "$1" "$files"
      # printf '%s\n' "$listing" | grep -qx "commented out"
      printf '%s\n' "$listing" | sed -n 's#x#y#p'
      cmd | grep -v foo | sort
      cmd | grep -c needle
''';
    expect(_offenders(bad, 'bad'), hasLength(9));
    expect(_offenders(good, 'good'), isEmpty);
  });

  test('判据自校验：pbxproj 的 Run Script 被反转义后再扫', () {
    const String pbx = r'''
			shellScript = "set -euo pipefail\nif nm \"$LIB\" | grep -q ffc_abi; then\n  echo ok\nfi\n";
			shellScript = "/bin/bash \"$PROJECT_DIR/check_native_libs.sh\"\n";
''';
    final List<String> scripts = _pbxprojShellScripts(pbx);
    expect(scripts, hasLength(2));
    expect(scripts.first, contains('if nm "\$LIB" | grep -q ffc_abi; then\n'));
    expect(_offenders(scripts.first, 'pbx'), hasLength(1));
    expect(_offenders(scripts.last, 'pbx'), isEmpty);
  });

  test('仓库里所有 shell 载体都不让 grep -q 做管道读端', () {
    final List<String> tracked = _trackedFiles();
    final Map<String, List<_ShellText>> surfaces = _shellSurfaces(tracked);

    // 规模哨兵：枚举塌了（git 不可用、路径变了、分类器坏了）时「零命中」与「全干净」退出码一样。
    final Iterable<String> paths = surfaces.keys;
    expect(
      paths.where((String p) => p.endsWith('.sh')).length,
      greaterThan(100),
    );
    expect(
      paths.where((String p) => p.startsWith('.github/workflows/')).length,
      greaterThan(10),
    );
    expect(
      paths.where((String p) => p.startsWith('.github/actions/')).length,
      greaterThan(3),
    );
    expect(
      paths,
      containsAll(<String>[
        'fushi/ios/check_native_libs.sh',
        'fushi/ios/Runner.xcodeproj/project.pbxproj',
        'fushi/macos/Runner.xcodeproj/project.pbxproj',
        'fushi/android/gradlew',
      ]),
    );
    expect(
      surfaces['fushi/macos/Runner.xcodeproj/project.pbxproj']!.any(
        (_ShellText t) => t.text.contains('set -euo pipefail'),
      ),
      isTrue,
      reason: 'pbxproj 的 shellScript 没被正确抽出',
    );

    // 扫描面反向校验：凡会开 pipefail 的可执行文本都必须被上面的分类器认成 shell 载体，
    // 否则新出现的载体格式（比如在别的构建文件里内联 bash）会静默落在守卫外面——
    // check_native_libs.sh 就是这样漏掉的。文档 / 测试源码 / 数据文件里提到 pipefail 不算载体。
    final List<String> unclassified = <String>[
      for (final String path in tracked)
        if (!surfaces.containsKey(path) &&
            !RegExp(r'\.(md|dart|json|txt|png|jpg|svg)$').hasMatch(path) &&
            File('../$path').existsSync() &&
            File('../$path').lengthSync() < 4 * 1024 * 1024 &&
            RegExp(
              r'(?:-o\s+|-[a-z]*o\s*)pipefail|set\s+-[a-z]*o\s+pipefail',
            ).hasMatch(_readRepoFile(path)))
          path,
    ];
    expect(
      unclassified,
      isEmpty,
      reason:
          '这些文件开了 pipefail，但守卫不认得它们是 shell 载体；在 _shellTextsOf 里加上这种格式：\n'
          '${unclassified.join('\n')}',
    );

    final List<String> hits = <String>[
      for (final List<_ShellText> texts in surfaces.values)
        for (final _ShellText t in texts) ..._offenders(t.text, t.label),
    ];
    expect(
      hits,
      isEmpty,
      reason:
          'pipefail 下 `… | grep -q` 会因写端 SIGPIPE 把命中读成未命中（BUG-2804 / BUG-5627）。'
          '变量改 `grep -q PATTERN <<< "\$var"`，命令输出改 `grep -q PATTERN < <(cmd)`：\n'
          '${hits.join('\n')}',
    );
  });
}
