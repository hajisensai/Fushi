// tests-for-changes: **
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// 守卫（BUG-2804 / BUG-5627 / 拍板台 infra-pipefail-early-exit-readers）：仓库里任何会被当 shell
/// 执行的代码，`grep -q` 及其他读够就退出的读端（head / sed q / awk exit / grep -m / read）都不许做管道
/// 的读端（第二条判据见 [_earlyExitPipeReader]）。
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

/// 第二条判据（拍板台 infra-pipefail-early-exit-readers）：同一 SIGPIPE 机制的其余早退读端。
///
/// 读够就退出的读端——`head`（含 `head -c`）、`sed …q`、`awk '{…; exit}'`、`grep -m N`、`read`、
/// `perl …exit/last`——在写端还没写完时关掉管道，写端吃 SIGPIPE（141；忽略 SIGPIPE 时是 EPIPE
/// 写错），pipefail 下整条管道非零：`set -e` 直接终止脚本，`x="$(cmd | head -n1)"` 一并失败。
/// 写端输出越大越必然，小输出也不保险（分几次 write 的写端，后一次 write 时读端可能已退出）。
/// 扫描面与第一条判据相同、同样不按「文件里写没写 pipefail」放行，理由见上文。
///
/// 正确写法：让读端读完全部输入，或干脆不经管道。
/// - 取前 N 行：`| sed -n 1p` / `| sed -n '1,Np'`（不带 q 的 sed 读到 EOF；写端真失败仍由 pipefail 报出）；
/// - 文件取前 N 行：`grep -m N PATTERN file`、`sed -n 1p file`（不读管道）；
/// - awk 取首个匹配：`awk '/re/ && !n++ {print $1}'`（不 exit，读完）；
/// - 变量截断：`${var:0:N}`、`sed -n 1p <<< "$var"`；
/// - 必须早退（写端无界又只要开头）：`head -c N < <(cmd)`——写端不在管道里，退出码不进 pipefail。
/// 确有理由保留管道早退的，在同一行或上一行写 `# pipefail-safe: <理由>`（理由必填）。
final RegExp _earlyExitPipeReader = RegExp(
  r'''(?:^|[^|])\|(?!\|)\s*(?:command\s+)?(?:'''
  // head / head -n / head -c；`head=` 这类文本不算。
  r'''head(?=\s|$|\)|;|`)'''
  // `| read x`：只读一行就退出。
  r'''|read\b(?!\s*=)'''
  // grep -m N / --max-count：读够 N 个命中就退出。
  r'''|[ef]?grep\b[^|;&]*?\s(?:-[A-Za-z]*m[0-9A-Za-z]*|--max-count)\b'''
  // sed 脚本里的 q / Q 命令（`sed 1q`、`sed -n '/re/{p;q}'`）；`s/q/x/` 里正则中的 q 不算。
  r'''|sed\b[^|]*?[;{'"\s0-9$/]\s*[qQ](?=[\s;}'"0-9]|$)'''
  // awk / perl 程序里的 exit / last。
  r'''|awk\b[^|]*?\bexit\b'''
  r'''|perl\b[^|]*?\b(?:exit|last)\b'''
  r''')''',
);

/// 豁免标记：`# pipefail-safe: <理由>`，理由不得为空。
final RegExp _pipefailSafeMarker = RegExp(r'#\s*pipefail-safe:\s*\S');

/// YAML 块标量指示符（`run: |`、`- |`、`key: |-`）：行尾这个 `|` 不是管道，不拼续行。
final RegExp _yamlBlockScalar = RegExp(r'(?:^-|:)\s*\|[-+]?[0-9]?$');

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
          t.endsWith('\\') ||
          (t.endsWith('|') &&
              !t.endsWith('||') &&
              !_yamlBlockScalar.hasMatch(t.trim()));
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

/// 第二条判据的违规：早退读端做管道读端，且本逻辑行与上一逻辑行都没有 `# pipefail-safe: <理由>`。
List<String> _earlyExitOffenders(String text, String label) {
  final List<String> hits = <String>[];
  String previous = '';
  for (final (int line, String code) in _logicalLines(text)) {
    final bool comment = code.trimLeft().startsWith('#');
    if (!comment &&
        _earlyExitPipeReader.hasMatch(code) &&
        !_pipefailSafeMarker.hasMatch(code) &&
        !_pipefailSafeMarker.hasMatch(previous)) {
      hits.add('$label:$line: ${code.trim()}');
    }
    previous = code;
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

  test('早退读端判据自校验：抓得到违规写法，放过正确写法与带理由的豁免（合成语料）', () {
    const String bad = r'''
      ndk="$(sed -n 's/^Pkg=//p' "$f" 2>/dev/null | head -n 1 || true)"
      echo "$unversioned" | head -40 | sed 's/^/  - /' >&2
      "$ffmpeg" -hide_banner -version | head -1
      tail -c "+$off" "$log" | head -c "$n" || lost_session
      KEY_ID="$(gpg --list-secret-keys --with-colons | awk -F: '/^fpr/{print $10; exit}')"
      ls -t dist/*.tar.gz | sed 1q
      cmd | sed -n '/re/{p;q}'
      cmd | grep -m1 needle
      cmd | grep --max-count=3 needle
      printf '%s\n' "$x" | read -r first
      cmd | perl -ne 'print; last'
      IDENTITY="$(security find-identity -v -p codesigning \
        | grep 'Developer ID Application' | head -n 1)"
      x="$(find . -name '*.so' |
        head -n 1)"
      x=`find "$d" -type f | head -n 1`
      # pipefail-safe:
      cmd | head -n 1
''';
    const String good = r'''
      ndk="$(sed -n 's/^Pkg=//p' "$f" 2>/dev/null | sed -n 1p || true)"
      echo "$unversioned" | sed -n '1,40p' | sed 's/^/  - /' >&2
      head -c "$n" < <(tail -c "+$off" "$log") || lost_session
      KEY_ID="$(gpg --list-secret-keys --with-colons | awk -F: '/^fpr/ && !n++ {print $10}')"
      grep -m 300 -nE 'error:' "$log" || true
      head -n 1 "$file"
      sed -n 's/q/Q/p' "$file" | sort
      echo "$out" | sed 's/quit/q/g'
      printf '%s | head=%s\n' "$url" "$sha"
      while IFS= read -r line; do echo "$line"; done < <(cmd)
      # cmd | head -n 1
      # pipefail-safe: 写端是 printf 一个短常量，一次 write 写完
      printf 'abc\n' | head -n 1
      cmd | head -n 1  # pipefail-safe: 写端已退出后才读
      steps:
        - run: |
            head -n 5 notes.txt
          shell: bash
''';
    expect(_earlyExitOffenders(bad, 'bad'), hasLength(15));
    expect(_earlyExitOffenders(good, 'good'), isEmpty);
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

  test('仓库里所有 shell 载体都不让 grep -q 及其他早退读端做管道读端', () {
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

    final List<String> earlyExitHits = <String>[
      for (final List<_ShellText> texts in surfaces.values)
        for (final _ShellText t in texts)
          ..._earlyExitOffenders(t.text, t.label),
    ];
    expect(
      earlyExitHits,
      isEmpty,
      reason:
          'pipefail 下读够就退出的管道读端（head / sed q / awk exit / grep -m / read）会让写端吃 '
          'SIGPIPE，整条管道判失败（拍板台 infra-pipefail-early-exit-readers）。'
          '取前 N 行改 `| sed -n 1p` / `| sed -n \'1,Np\'`，awk 改 `/re/ && !n++ {…}` 不 exit，'
          '文件直接 `grep -m N re file`，必须早退用 `head -c N < <(cmd)`；'
          '确有理由保留的写 `# pipefail-safe: <理由>`：\n'
          '${earlyExitHits.join('\n')}',
    );
  });
}
