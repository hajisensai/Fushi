// 守卫：仓库里的脚本不得把一个完整克隆变成浅克隆。
//
// 背景（真实事故，2026-11-28）：packages/fushi_lints/tool/ci_gate.sh 为了在 CI 的
// 浅克隆里拿到基线提交，无条件执行带 depth 的 fetch。同一个脚本在开发者本机也
// 跑，而在完整克隆里带 depth 的 fetch 会写 .git/shallow、把历史在那个提交处截断。
// 本机的 .git 是主 checkout 与全部 worktree 共用的，于是所有并行会话的
// rev-list --count（发布序号）、merge-base、rebase --onto、blame 一起坏掉。
//
// 判据：扫描面里每一处「浅取」参数（depth / shallow-since / shallow-exclude /
// deepen），必须属于下面三种之一，否则红——
//
//   1. 新建仓库：`git clone`（新目录，谈不上截断谁）；
//   2. 脚本自己建的仓库：命令带 `-C <目录>`，而同一个文件前面有一行对同一个
//      `<目录>` 做 `git init` / `git clone`（mktemp 出来的临时仓库、脚本自己的
//      源码缓存目录）；
//   3. 有「已经是浅克隆」的前置判断：同一个文件里、这一行之前出现
//      `rev-parse --is-shallow-repository`（只在本来就浅的仓库里才按 depth 取）。
//
// 不带 `-C` 的 fetch / pull 操作的是「当前仓库」——也就是开发者的仓库，只能走 3。
// 认不出是什么命令的一律按 fetch 处理（宁可红，让人把它写成认得出的形状）。
//
// 行为层面的守卫（真的起 git 仓库跑脚本、量跑完是否仍非浅）在
// packages/fushi_lints/test/resolve_base_test.dart。
//
// 扫描面：.github/、tool/、tools/、script/、ci/、services/、fushi/tool/、packages/*/tool/、
// native/（各模块的构建脚本）下的脚本与 workflow。纯 dart:io，不依赖 Flutter 运行时。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import '../helpers/scan_scale.dart';

/// 从当前 cwd 向上找含 docs/BUGS.md 的仓库根。
Directory _repoRoot() {
  Directory dir = Directory.current;
  for (int i = 0; i < 6; i++) {
    if (File('${dir.path}/docs/BUGS.md').existsSync()) return dir;
    final Directory parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  fail('找不到含 docs/BUGS.md 的仓库根（从 ${Directory.current.path} 向上）');
}

/// 扫描根（仓库相对）。`packages/*/tool` 在 [_scanRoots] 里展开。
const List<String> _fixedRoots = <String>[
  '.github',
  'tool',
  'tools',
  'script',
  'ci',
  'fushi/tool',
  'native',
  'services',
];

/// 不往里走的目录：构建产物、依赖缓存、原样收进来的第三方源码。
bool _skipDirectory(String name) =>
    const <String>{
      'target',
      'build',
      'node_modules',
      'third_party',
      'prebuilt',
    }.contains(name) ||
    name.startsWith('.') && name != '.github' ||
    name.endsWith('_external');

/// 会执行命令的文本文件：脚本与 workflow / action 定义。
bool _isScript(String path) {
  const List<String> exts = <String>[
    '.sh',
    '.bash',
    '.ps1',
    '.psm1',
    '.bat',
    '.cmd',
    '.py',
    '.dart',
    '.mjs',
    '.cjs',
    '.js',
    '.yml',
    '.yaml',
  ];
  final String lower = path.toLowerCase();
  return exts.any(lower.endsWith);
}

List<Directory> _scanRoots(Directory repoRoot) {
  final List<Directory> roots = <Directory>[];
  for (final String rel in _fixedRoots) {
    final Directory dir = Directory('${repoRoot.path}/$rel');
    if (!dir.existsSync()) {
      fail('扫描根不存在：$rel —— 守卫的路径常量过期了，先修守卫');
    }
    roots.add(dir);
  }
  final Directory packages = Directory('${repoRoot.path}/packages');
  if (!packages.existsSync()) fail('扫描根不存在：packages');
  for (final FileSystemEntity e in packages.listSync()) {
    final Directory tool = Directory('${e.path}/tool');
    if (e is Directory && tool.existsSync()) roots.add(tool);
  }
  return roots;
}

void _collect(Directory dir, List<File> out) {
  for (final FileSystemEntity e in dir.listSync(followLinks: false)) {
    final String name = e.uri.pathSegments.lastWhere(
      (String s) => s.isNotEmpty,
    );
    if (e is Directory) {
      if (!_skipDirectory(name)) _collect(e, out);
    } else if (e is File && _isScript(e.path)) {
      out.add(e);
    }
  }
}

/// 「浅取」参数。针拆开拼，免得本文件自己被扫到。
final RegExp _shallowFlag = RegExp(
  '--(?:${'dep'}th|${'shallow'}-since|${'shallow'}-exclude|${'dee'}pen)'
  // 后面跟着运算符 / 语句结尾的是代码里的自减（`--depth === 0`、`--depth;`），
  // 不是命令行参数。
  r'(?![\w-])(?!\s*(?:[;)\]<>!]|==|$))',
  multiLine: true,
);

/// 「已经是浅克隆」的判断。
const String _shallowProbe = '--is-shallow-${'repository'}';

final RegExp _comment = RegExp(r'^\s*(#|//|\*|::|rem\s)', caseSensitive: false);
final RegExp _word = RegExp(r'[A-Za-z_]+');

/// `-C <目录>`：shell 写法（`-C "$WORK"`）与参数表写法（`'-C', $Src,`）都认。
final RegExp _dashC = RegExp(r'''-C['"]?\s*,?\s+(['"]?[$\w{}./\\:-]+['"]?)''');

String _bare(String token) => token.replaceAll(RegExp(r'''['",]'''), '');

/// [text]（文件 [path] 的内容）里不合规的浅取，每处一句话。
List<String> shallowFetchProblems(String path, String text) {
  final List<String> lines = text.split('\n');
  final List<String> problems = <String>[];
  for (int i = 0; i < lines.length; i++) {
    final String line = lines[i];
    if (_comment.hasMatch(line) || !_shallowFlag.hasMatch(line)) continue;
    final Set<String> words = <String>{
      for (final RegExpMatch m in _word.allMatches(line)) m[0]!,
    };
    // 不是 git：ostree 自己的 depth 参数。
    if (words.contains('ostree') && !words.contains('git')) continue;
    // 1. 新建仓库。
    if (words.contains('clone')) continue;

    final List<String> before = lines.sublist(0, i);
    // 3. 前面判断过「已经是浅克隆」。
    if (before.any(
      (String l) => !_comment.hasMatch(l) && l.contains(_shallowProbe),
    )) {
      continue;
    }
    // 2. 目标是脚本自己建的仓库。
    final RegExpMatch? target = _dashC.firstMatch(line);
    if (target != null) {
      final String dir = _bare(target[1]!);
      final bool ownedByScript = before.any((String l) {
        if (_comment.hasMatch(l)) return false;
        final Set<String> w = <String>{
          for (final RegExpMatch m in _word.allMatches(l)) m[0]!,
        };
        return w.contains('git') &&
            (w.contains('init') || w.contains('clone')) &&
            RegExp('${RegExp.escape(dir)}(?![\\w/\\\\])').hasMatch(_bare(l));
      });
      if (ownedByScript) continue;
    }
    problems.add(
      '$path:${i + 1}: ${line.trim()}\n'
      '    ${target == null ? '它取的是当前仓库（可能是开发者本机的完整克隆）' : '看不出 ${_bare(target[1]!)} 是脚本自己建的仓库'}'
      '，前面却没有「已经是浅克隆」的判断',
    );
  }
  return problems;
}

void main() {
  group('判据', () {
    test('事故原样：当前仓库里无条件带 depth 的 fetch -> 红', () {
      const String flag = '--${'dep'}th=1';
      final List<String> problems = shallowFetchProblems('x.sh', '''
set -euo pipefail
if [[ -z "\$base" ]]; then
  git fetch --no-tags $flag origin develop
elif ! git cat-file -e "\$base^{commit}"; then
  git fetch --no-tags $flag origin "\$base"
fi
''');
      expect(problems, hasLength(2));
      expect(problems.first, startsWith('x.sh:3: git fetch'));
      expect(problems.first, contains('当前仓库'));
    });

    test('先判断已经是浅克隆 -> 通过；判断写在后面 / 写在注释里 -> 红', () {
      const String flag = '--${'dep'}th=1';
      const String probe = 'git rev-parse $_shallowProbe';
      expect(
        shallowFetchProblems('x.sh', '''
if [[ "\$($probe)" == true ]]; then
  git fetch $flag origin "\$1"
fi
'''),
        isEmpty,
      );
      expect(
        shallowFetchProblems('x.sh', '''
git fetch $flag origin "\$1"
$probe
'''),
        hasLength(1),
      );
      expect(
        shallowFetchProblems('x.sh', '''
# $probe
git fetch $flag origin "\$1"
'''),
        hasLength(1),
      );
    });

    test('脚本自己建的仓库（-C 目标前面 init / clone 过）-> 通过；别的目录 -> 红', () {
      const String flag = '--${'dep'}th';
      expect(
        shallowFetchProblems('x.sh', '''
WORK="\$(mktemp -d)"
git -C "\$WORK" init -q
git -C "\$WORK" fetch -q $flag=1 origin update-manifest
'''),
        isEmpty,
      );
      expect(
        shallowFetchProblems('x.ps1', '''
Invoke-Checked git @('clone', '$flag', '1', 'https://example.invalid/a', \$Src)
Invoke-Checked git @('-C', \$Src, 'submodule', 'update', '--init', '$flag', '1')
'''),
        isEmpty,
      );
      final List<String> other = shallowFetchProblems('x.sh', '''
git -C "\$WORK" init -q
git -C "\$WORKTREE" fetch -q $flag=1 origin develop
''');
      expect(other, hasLength(1));
      expect(other.single, contains(r'看不出 $WORKTREE 是脚本自己建的仓库'));
    });

    test('其它浅取参数、参数表写法、pull 同样算；clone 与 ostree 不算', () {
      String flag(String name) => '--$name';
      expect(
        shallowFetchProblems(
          'x.sh',
          'git fetch ${flag('${'shallow'}-since')}=2026-01-01 origin\n',
        ),
        hasLength(1),
      );
      expect(
        shallowFetchProblems(
          'x.sh',
          'git pull ${flag('${'dee'}pen')}=3 origin develop\n',
        ),
        hasLength(1),
      );
      expect(
        shallowFetchProblems(
          'x.py',
          'subprocess.run(["git", "fetch", "${flag('${'dep'}th')}", "1"])\n',
        ),
        hasLength(1),
      );
      expect(
        shallowFetchProblems(
          'x.sh',
          'git clone ${flag('${'dep'}th')} 1 https://example.invalid/a dir\n'
              'ostree --repo=r pull --mirror ${flag('${'dep'}th')}=5 live\n',
        ),
        isEmpty,
      );
      // 代码里的自减不是命令行参数。
      expect(
        shallowFetchProblems(
          'x.js',
          "if (c === '}' && ${flag('${'dep'}th')} === 0) return i;\n"
              '${flag('${'dep'}th')};\n',
        ),
        isEmpty,
      );
    });
  });

  test('仓库里的脚本 / workflow 不会把完整克隆变成浅克隆', () {
    final Directory root = _repoRoot();
    final List<File> files = <File>[];
    for (final Directory dir in _scanRoots(root)) {
      _collect(dir, files);
    }

    final List<String> problems = <String>[];
    int shallowLines = 0;
    for (final File file in files) {
      final String text;
      try {
        text = file.readAsStringSync();
      } on FileSystemException {
        continue; // 不是 UTF-8 文本（个别 .bat 是本地代码页）
      }
      if (!_shallowFlag.hasMatch(text)) continue;
      final String rel = file.path
          .substring(root.path.length + 1)
          .replaceAll(r'\', '/');
      shallowLines += text
          .split('\n')
          .where(
            (String l) => !_comment.hasMatch(l) && _shallowFlag.hasMatch(l),
          )
          .length;
      problems.addAll(shallowFetchProblems(rel, text));
    }

    expectScanScale(
      files.length,
      what: '脚本 / workflow 文件',
      atLeast: 600,
      measured: 765,
    );
    // 匹配器没瞎：扫描面里确实有浅取（各第三方源码的 clone、临时仓库的 fetch、
    // resolve_base.sh 里浅克隆分支的那一处）。
    expectScanScale(shallowLines, what: '带浅取参数的行', atLeast: 12, measured: 16);

    expect(
      problems,
      isEmpty,
      reason:
          '这些脚本会在一个可能是完整克隆的仓库里做浅取，把它的历史截断：\n'
          '${problems.join('\n')}\n\n'
          '在完整克隆里带 depth 的 fetch 会写 .git/shallow；本机的 .git 是主 checkout '
          '与全部 worktree 共用的。改法：先 `git rev-parse $_shallowProbe`，只有'
          '本来就是浅克隆时才带 depth，否则不带 depth 地取（基线已在本地就不取）；'
          '参照 packages/fushi_lints/tool/resolve_base.sh。',
    );
  });
}
