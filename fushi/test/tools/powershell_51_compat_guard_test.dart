// 守卫：被真正的 Windows PowerShell 5.1 执行的 .ps1 不得使用 PowerShell 7 /
// .NET Core 专属 API。
//
// 背景 BUG-1208：PR#528 给 native/galgame_hook/tools/build_distribution.ps1 加
// 「递归打包 x64 Unity 提取运行时」时用了 [IO.Path]::GetRelativePath —— 那是
// .NET Core / netstandard2.1+ 才有的 API。CI 的 windows runner 用
// `powershell -File` 调它，那是 Windows PowerShell 5.1（.NET Framework 4.x），
// 方法根本不存在，打包步骤当场 MethodNotFound 崩掉，develop 的
// 「Build Desktop and Apple Release Artifacts」整条发布链全红。C++ 全绿，
// 挂的是打包脚本 —— 单测和 CTest 都覆盖不到这一层，所以需要这条静态守卫。
//
// 受约束脚本集合是**从 CI 的 YAML 反推**的，不是手工清单：凡被
// `powershell ... -File <path>` 调用的就按 5.1 约束；`pwsh` 调用的是 PS7，
// 不受此限（仓库里绝大多数 .ps1 走 pwsh，禁掉 PS7 语法会误伤）。新增一处
// `powershell -File` 调用，对应脚本自动进入守卫范围。
//
// 扫的是 CI 实际执行的全部 YAML（workflows + composite actions，唯一枚举入口
// `ciYamlSourcePaths`）：复用构建把 galgame 打包搬进 build-galgame-helper 那次，
// 只扫 .github/workflows 的旧写法当场扫空了 build_distribution.ps1。调用参数是
// `native/$crate/$script` 这种运行时拼出来的，按原生库登记表（native/crates.json 的
// build.windows）展开；别的写法解析不了就判红，不静默放过。
//
// 纯 dart:io，不依赖 Flutter 运行时；cwd 是 fushi/，所以跨出仓库根用 '../'。
//
// 受约束脚本集合是运行时从 yml 里解析出来的，源码里没有那些 .ps1 的路径字面量，
// 所以 `tool/tests_for_changes.dart` 的静态提取看不见它们 —— 这里显式声明触发面。
// tests-for-changes: **/*.ps1

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/native_registry.dart' show nativeCrates;
import '../helpers/workflow_yaml.dart' show ciYamlFile, ciYamlFiles;

/// 从当前 cwd 向上找含 .github/workflows 的仓库根。
Directory _repoRoot() {
  var dir = Directory.current;
  for (var i = 0; i < 6; i++) {
    if (Directory('${dir.path}/.github/workflows').existsSync()) return dir;
    final Directory parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  fail('找不到含 .github/workflows 的仓库根（从 ${Directory.current.path} 向上）');
}

/// 匹配 `powershell ... -File <path>`（真 5.1），不匹配 `pwsh ... -File <path>`。
/// 前置 (?<![\w-]) 防止匹配到某个以 powershell 结尾的别的词。
/// 参数可带单 / 双引号（引号内可含 `$变量`，交给 resolveScripts 展开）。
final RegExp _ps51Invocation = RegExp(
  r'''(?<![\w.-])powershell(?:\.exe)?(?![\w.-])[^\r\n]*?-File\s+(?:"([^"]+)"|'([^']+)'|([^\s"']+))''',
);

/// 原生库构建脚本的运行时路径（setup-fushi-native / host-test-libs 按登记表逐个构建）。
const String _registryBuildScript = r'native/$crate/$script';

/// 5.1 上不存在 / 行为不同的写法。只收「不可能作为数据出现」的 API、参数和
/// 自动变量；`&&` / `||` 这类同时可能是别的 shell 的字面量的，靠下面的
/// 字符串剥离后再判。
const Map<String, String> _forbidden = <String, String>{
  r'::\s*GetRelativePath\s*\(':
      '[IO.Path]::GetRelativePath 是 .NET Core / netstandard2.1+ only，5.1 没有（BUG-1208 就是它）',
  r'::\s*GetFullPath\s*\([^)]*,':
      '[IO.Path]::GetFullPath 的双参数重载是 .NET Core only，5.1 只有单参数版',
  r'::\s*(TrimEndingDirectorySeparator|EndsInDirectorySeparator)\s*\(':
      '[IO.Path] 的该方法是 .NET Core only',
  r'::\s*HashData\s*\(': '::HashData 是 .NET 5+ only',
  r'\[System\.Text\.Json': 'System.Text.Json 不在 .NET Framework 4.x 里',
  r'-AsHashtable\b': 'ConvertFrom-Json -AsHashtable 是 PS 6+ only',
  r'\$Is(Windows|Linux|MacOS)\b':
      r'$IsWindows/$IsLinux/$IsMacOS 是 PS 6+ 自动变量，5.1 下恒为 $null',
  r'\$PSStyle\b': r'$PSStyle 是 PS 7.2+ only',
  r'-Parallel\b': 'ForEach-Object -Parallel 是 PS 7+ only',
  r'\bJoin-String\b': 'Join-String 是 PS 6.2+ only',
  r'\bTest-Json\b': 'Test-Json 是 PS 6+ only',
  r'\bStart-ThreadJob\b': 'Start-ThreadJob 5.1 需额外装模块，CI 上没有',
  r'-AsByteStream\b': '-AsByteStream 是 PS 6+ only（5.1 用 -Encoding Byte）',
  r'utf8NoBOM': '-Encoding utf8NoBOM 是 PS 6+ only',
  r'-SkipHttpErrorCheck\b': '-SkipHttpErrorCheck 是 PS 7+ only',
  r'-RelativeBasePath\b': 'Resolve-Path -RelativeBasePath 是 PS 7+ only',
  r'-LeafBase\b': 'Split-Path -LeafBase 是 PS 6+ only',
  r'\?\?': 'PS 7 的 null 合并 / null 条件运算符，5.1 是 parser error',
  r'(?<![\w&])&&(?!&)': 'pipeline chain 运算符 && 是 PS 7+ only，5.1 是 parser error',
  r'(?<![\w|])\|\|(?!\|)':
      'pipeline chain 运算符 || 是 PS 7+ only，5.1 是 parser error',
};

/// 剥掉引号内字面量和注释，只留可执行代码。
///
/// 顺序是关键：先剥字符串，这样 (a) 字符串里的 '#' 不会把后面的真代码误删；
/// (b) 作为**数据**传给 bash / GitHub Actions 表达式的 '&&' '||'（仓库里
/// tool/check_release_policy.ps1 就有）不会误报。
String _codeOnly(String line) {
  String s = line
      .replaceAll(RegExp(r"'[^']*'"), "''")
      .replaceAll(RegExp(r'"[^"]*"'), '""');
  final int hash = s.indexOf('#');
  if (hash >= 0) s = s.substring(0, hash);
  return s;
}

/// here-string（`@'…'@` / `@"…"@`）的正文是数据——典型是 `Add-Type -TypeDefinition` 的
/// C# 源码（`if (a == x || b == y)` 是 C#，不是 PS 7 的 pipeline chain）——与引号内字面量
/// 一样不算可执行代码。返回与 [lines] 等长（行号不变）、正文行置空的列表；开头行保留
/// `@'` 之前的部分，结尾行保留 `'@` 之后的部分。PowerShell 要求结尾标记顶格。
List<String> _maskHereStrings(List<String> lines) {
  final RegExp opener = RegExp(r'''@(['"])\s*$''');
  final List<String> out = <String>[];
  String? closer;
  for (final String line in lines) {
    if (closer != null) {
      if (line.startsWith(closer)) {
        out.add(line.substring(closer.length));
        closer = null;
      } else {
        out.add('');
      }
      continue;
    }
    final RegExpMatch? open = opener.firstMatch(line);
    if (open != null) {
      closer = '${open[1]}@';
      out.add(line.substring(0, open.start));
      continue;
    }
    out.add(line);
  }
  return out;
}

void main() {
  final Directory root = _repoRoot();

  test('here-string 正文按数据剥掉，前后的代码照查', () {
    expect(
      _maskHereStrings(<String>[
        r"Add-Type -TypeDefinition @'",
        '    if (a == null || b == null) { return; }',
        r"'@ ; $x ?? 1",
        r'$y = @"',
        r'    a && b',
        r'"@',
        r'Get-Item x || exit 1',
      ]),
      <String>[
        'Add-Type -TypeDefinition ',
        '',
        r' ; $x ?? 1',
        r'$y = ',
        '',
        '',
        r'Get-Item x || exit 1',
      ],
    );
  });

  /// 登记表里每个 crate 的 Windows 构建脚本（`native/<crate>/<build.windows>`，只取 .ps1）。
  late final Set<String> registryScripts = <String>{
    for (final String crate in nativeCrates(root.path, <String>['list']))
      for (final String script in nativeCrates(root.path, <String>[
        'get',
        crate,
        'build.windows',
      ]))
        if (script.endsWith('.ps1')) 'native/$crate/$script',
  };

  /// 一处 `-File` 参数实际可能执行的脚本；解析不了的记进 [unresolved]。
  Set<String> resolveScripts(String arg, String site, List<String> unresolved) {
    final String path = arg.replaceAll(r'\', '/');
    if (!path.contains(r'$')) return <String>{path};
    if (path == _registryBuildScript) return registryScripts;
    unresolved.add('$site: powershell -File $arg');
    return const <String>{};
  }

  /// 从 CI 执行的全部 YAML 反推「被 5.1 执行」的脚本相对路径。
  ({Set<String> scripts, List<String> unresolved}) ps51Scripts() {
    final Set<String> found = <String>{};
    final List<String> unresolved = <String>[];
    for (final String yaml in ciYamlFiles()) {
      final String text = ciYamlFile(yaml).readAsStringSync();
      for (final RegExpMatch m in _ps51Invocation.allMatches(text)) {
        final String arg = m.group(1) ?? m.group(2) ?? m.group(3)!;
        final int line = '\n'.allMatches(text.substring(0, m.start)).length + 1;
        found.addAll(resolveScripts(arg, '$yaml:$line', unresolved));
      }
    }
    return (scripts: found, unresolved: unresolved);
  }

  test('CI 里确实存在 powershell -File 调用（守卫不能扫了个空）', () {
    final (:Set<String> scripts, :List<String> unresolved) = ps51Scripts();
    expect(
      unresolved,
      isEmpty,
      reason:
          '这些 `powershell -File` 的参数是运行时拼的、守卫解析不出执行哪个脚本。'
          '改成字面量路径，或在 resolveScripts 里接上它的真相源：\n'
          '${unresolved.join('\n')}',
    );
    // 自校验：如果调用形式变了导致一个脚本都没扫到，这条守卫就成了永远绿的
    // 摆设（BUG-1157 那一类「零执行伪装成通过」）。宁可在这里红。
    expect(
      scripts,
      isNotEmpty,
      reason:
          '没有从 CI 的 YAML 里解析出任何 `powershell -File` 调用，'
          '守卫会扫空 —— 检查 _ps51Invocation 正则是否跟不上调用写法变化',
    );
    expect(
      scripts,
      containsAll(<String>[
        'native/galgame_hook/tools/build_distribution.ps1',
        'native/galgame_hook/tools/install_into_bundle.ps1',
      ]),
      reason:
          'galgame helper 打包脚本（在 composite action build-galgame-helper 里）'
          '必须仍由 5.1 执行并受本守卫覆盖（BUG-1208）',
    );
    expect(
      scripts,
      contains('native/fushi_compute/build_windows_dll.ps1'),
      reason: '按登记表展开的原生库构建脚本（setup-fushi-native / host-test-libs）也要覆盖',
    );
  });

  test('被 5.1 执行的 .ps1 不含 PowerShell 7 / .NET Core 专属写法', () {
    final List<String> offenders = <String>[];
    for (final String rel in ps51Scripts().scripts) {
      final File f = File('${root.path}/$rel');
      expect(f.existsSync(), isTrue, reason: 'CI 引用了不存在的脚本：$rel');
      final List<String> lines = f.readAsLinesSync();
      final List<String> masked = _maskHereStrings(lines);
      for (int i = 0; i < lines.length; i++) {
        final String code = _codeOnly(masked[i]);
        if (code.trim().isEmpty) continue;
        _forbidden.forEach((String pattern, String why) {
          if (RegExp(pattern).hasMatch(code)) {
            offenders.add('$rel:${i + 1}: $why\n    ${lines[i].trim()}');
          }
        });
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '以下写法在 Windows PowerShell 5.1 上不可用，而 CI 正是用 '
          '`powershell -File` 跑这些脚本：\n${offenders.join('\n')}',
    );
  });
}
