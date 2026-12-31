// 守卫：仓库里的脚本不得把一个完整克隆变成浅克隆。
//
// 规则、登记与全仓扫描的实现都在 fushi/test/tools/shallow_fetch_guard.dart（纯 dart:io，
// 背景、词法规则的逐条结论、挡不住的写法都写在它的文件头）。这里是它的单测，
// 加上两件只有测试能做的事：在全量 / 快门里跑同一次全仓扫描，以及钉住
// 「触发面与扫描面对齐」。
//
// 守卫扫的是 `git ls-files` 的全部被追踪文件，所以任何文件被改都要跑它。下面这行
// 是 tool/tests_for_changes.dart 认的触发声明（本地预检与 main.yml 快门据此选中
// 本文件）；CI 上另由 .github/workflows/history-guard.yml 对每条 PR / 每次推送
// 无条件跑同一份实现。两处都由本文件末尾的测试钉住。
//
// tests-for-changes: **

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

import 'shallow_fetch_guard.dart' hide main;
import '../../tool/test_flow/ci_workflows.dart';
import '../../tool/tests_for_changes.dart'
    show extractDeclaredTriggerGlobs, globToRegExp;
import '../helpers/scan_scale.dart';

void main() {
  test('history checks supersede old PR heads without losing push ranges', () {
    final String source = File(
      '../.github/workflows/history-guard.yml',
    ).readAsStringSync();
    expect(
      source,
      contains(
        r'group: history-guard-${{ github.event_name }}-${{ github.event.pull_request.number || github.ref }}',
      ),
    );
    expect(
      source,
      contains(
        r"cancel-in-progress: ${{ github.event_name == 'pull_request' }}",
      ),
    );
    // A replaced push loses no range: every check compares against the head of
    // the last run that finished.
    expect(source, contains('run: python3 tool/push_range_base.py'));
    expect(
      'BASE_SHA: \${{ steps.range.outputs.base }}'.allMatches(source),
      hasLength(3),
    );
  });
  // 测试语料里的参数同样拆开拼。
  const String depth = '--$depthName';
  const String deepen = '--$deepenName';
  const String since = '--$boundaryName-since';
  const String exclude = '--$boundaryName-exclude';
  const String updateBoundary = '--update-$boundaryName';
  const String unBoundary = '--${'un'}$boundaryName';
  const String probe = 'git rev-parse $shallowProbe';

  /// [text] 里算数的行号（1 起）。
  List<int> at(String path, String text) => <int>[
    for (final ShallowHit hit in shallowHits(path, text)) hit.lineNumber,
  ];
  int only(String line, {String path = 'x.sh'}) => at(path, '$line\n').length;

  group('任何一行出现浅取参数都算数', () {
    test('事故原样：当前仓库里无条件带 depth 的 fetch', () {
      final List<ShallowHit> hits = shallowHits('x.sh', '''
set -euo pipefail
if [[ -z "\$base" ]]; then
  git fetch --no-tags $depth=1 origin develop
elif ! git cat-file -e "\$base^{commit}"; then
  git fetch --no-tags $depth=1 origin "\$base"
fi
''');
      expect(hits.map((ShallowHit h) => h.lineNumber), <int>[3, 5]);
      expect(
        '${hits.first}',
        startsWith('x.sh:3: git fetch --no-tags $depth=1 origin develop'),
      );
    });

    test('全部参数、前缀缩写、=值 / 空格取值 / 引号里', () {
      for (final String line in <String>[
        'git fetch $depth=1 origin',
        'git fetch $depth 1 origin',
        "['git', 'fetch', '$depth', '1']",
        'git fetch "$depth=\$n" origin',
        'git fetch $since=2026-01-01 origin',
        'git fetch $exclude=v1 origin',
        'git clone --$boundaryName-submodules u d',
        'git pull $deepen=3 origin develop',
        'git fetch $updateBoundary origin',
        'git fetch $unBoundary origin',
        'git submodule update --init $depth 1',
        // fetch / pull 里唯一的前缀。
        'git fetch ${depth.substring(0, 5)}=1 origin',
        'git fetch ${depth.substring(0, 6)}=1 origin',
        'git fetch ${deepen.substring(0, 5)}=1 origin',
        'git fetch ${deepen.substring(0, 6)}=1 origin',
        'git fetch ${since.substring(0, 11)}=x origin',
        'git fetch ${unBoundary.substring(0, 4)} origin',
        'git fetch ${unBoundary.substring(0, 7)} origin',
        'git fetch ${updateBoundary.substring(0, 10)} origin',
        // clone / submodule update 里更短的前缀就唯一。
        'git submodule update ${depth.substring(0, 4)} 1',
        'git -C "\$ROOT" submodule update ${depth.substring(0, 4)}=1',
        // 行尾。
        'args+=($depth',
        'x $depth',
      ]) {
        expect(only(line), 1, reason: line);
      }
    });

    test('别的参数、另一个键（fetch-depth）、普通的词不算', () {
      for (final String line in <String>[
        'fetch-$depthName: 1',
        '          fetch-$depthName: 0',
        'git fetch --d 1',
        'tool ${depth}s 3',
        'tool $depth-first',
        'tool ${deepen}ing',
        'tool --${deepenName.substring(0, 4)}est',
        'git push --delete origin x',
        'git checkout --detach',
        'tool --debug',
        'git config --unset x',
        'diff --unified=3',
        'git fetch --update-head-ok',
        'git fetch --upload-pack=x',
        'git clone --shared a b',
        'final int d = $depthName - 1;',
        probe,
        'final bool $boundaryName = isBoundary(repo);',
        '// $boundaryName copy of the list',
        '# see .gitignore for the $boundaryName ones',
      ]) {
        expect(only(line), 0, reason: line);
      }
    });

    test('取值必填的参数后面紧跟比较 / 逻辑 / 结束符号：是同名变量的自减，不算', () {
      for (final String line in <String>[
        "if (c === '}' && $depth === 0) return i;",
        "if (src[i] == '}' && $depth == 0) break;",
        'if ($depth != 0) continue;',
        'while ($depth > 0) {',
        'while ($depth >= 0) {',
        'if ($depth < 1) return;',
        'if ($depth <= 1) return;',
        '$depth;',
        '$depth ;',
        'for (i = 0; i < n; $depth) {',
        'final String c = stack[$depth];',
        'if ($depth && more) {',
        'if ($depth || done) {',
        'final int r = $depth ? a : b;',
        'if ($depth==0) return;',
        '\t$depth\t== 0;',
        // deepen 一族与前缀缩写同样必须带取值。
        '$deepen;',
        'if ($deepen == 0) return;',
        '${depth.substring(0, 5)};',
        'if (${depth.substring(0, 4)} == 0) return;',
      ]) {
        expect(only(line, path: 'x.dart'), 0, reason: line);
      }
    });

    test('git 的取值形态照旧算：单个等号、空格取值、取值后面才是结束符号', () {
      for (final String line in <String>[
        'git fetch $depth = 1 origin',
        'git fetch $depth =1 origin',
        'git fetch $depth= 1 origin',
        'git fetch $depth "\$n" origin',
        "git fetch $depth '1' origin",
        'git fetch $depth \$n origin',
        'git fetch $depth=\$n;',
        'git fetch $depth=1 && echo ok',
        'git fetch $depth=1 || true',
        'x="\$(git fetch $depth 1)"',
        '(cd "\$ROOT" && git fetch $depth 1)',
        'git fetch $depth 1; echo done',
        'git fetch origin $depth',
        'git fetch $depth \\',
        'git fetch $depth `',
        'git fetch $depth ^',
        'git fetch $depth %N% origin',
        'git fetch $deepen 1)',
        // 逗号后面可以跟取值（不带引号的列表写法），取偏严的一侧：算。
        'command: [git, fetch, $depth, 1, origin]',
        'walk(node, $depth, visited);',
        // 别的符号不在放行之列。
        'git fetch $depth: 1',
        'git fetch $depth | cat',
        'git fetch $depth & wait',
        'git fetch $depth} 1',
      ]) {
        expect(only(line), 1, reason: line);
      }
    });

    test('不带取值的参数后面跟什么都算（完整的真命令），不享受自减的放行', () {
      for (final String line in <String>[
        'git fetch $unBoundary;',
        'x="\$(git fetch $unBoundary)"',
        'git fetch $unBoundary && echo ok',
        'git fetch $unBoundary || true',
        'git fetch ${unBoundary.substring(0, 4)};',
        'git fetch $updateBoundary || true',
        '[ -n "\$x" ] && git fetch $updateBoundary;',
        '(git clone --$boundaryName-submodules)',
        // 以 shal 开头的整类不放行，哪怕后面是比较运算符。
        'if (--$boundaryName == 0) return;',
        '--$boundaryName;',
        'git fetch $since;',
      ]) {
        expect(only(line), 1, reason: line);
      }
    });

    test('不看这一行是什么命令：clone、别的工具、注释、文档里的指令都算', () {
      for (final String line in <String>[
        'git clone $depth 1 https://example.invalid/a dir',
        'git -c protocol.version=2 -C /tmp clone $since=2026-01-01 u d',
        '[ ! -d libass ] && git clone $depth 1 --branch \$v u libass',
        "Process.runSync('git', <String>['clone', '$depth=1', url, dir.path]);",
        'ostree --repo="\$repo" pull --mirror $depth="\$PRUNE_DEPTH" live',
        'codesign --force ${deepen.substring(0, 6)} --sign - "\$app"',
        'codesign "\$GIT" fetch $depth=1',
        '# git fetch $depth=1',
        '      # 不带 $depth 地取',
        '// git fetch $depth=1',
        '/// 在完整克隆里 git fetch $depth=1 会截断历史',
        ' * git fetch $depth=1',
        ':: git fetch $depth=1',
        'REM git fetch $depth=1',
        '<!-- git fetch $depth=1 -->',
        '#define CMD "git fetch $depth=1"',
        'DEPTH_ARG=$depth=1',
        'echo $depth=1 | xargs git fetch',
      ]) {
        expect(only(line), 1, reason: line);
      }
      // 文件类型也不看。
      for (final String path in <String>[
        'x.sh', 'x.ps1', 'x.bat', 'x.py', 'x.js', 'x.c', 'x.yml', 'x.json', //
        'x.cmake', 'CMakeLists.txt', 'Dockerfile', 'x.patch', 'x.xml', 'x', //
        '.claude/agents/x.md',
      ]) {
        expect(only('# 先 git fetch $depth=1', path: path), 1, reason: path);
      }
    });

    test('多行命令：带参数的那一行算，行号指到它', () {
      expect(at('x.sh', 'git fetch --no-tags \\\n  $depth=1 origin x\n'), <int>[
        2,
      ]);
      expect(at('x.ps1', 'git fetch --no-tags `\n  $depth=1 origin x\n'), <int>[
        2,
      ]);
      expect(
        at('x.py', '''
subprocess.run([
    "git",
    "fetch",
    "$depth",
    "1",
])
'''),
        <int>[4],
      );
      expect(
        at('x.yml', '''
      - run: >-
          git fetch origin
          $depth=1
'''),
        <int>[3],
      );
      // 补丁：加的、删的、上下文行都是文本里的一行。
      expect(
        at('x.patch', '''
@@ -1,2 +1,5 @@
 mkdir -p deps && cd deps
-    git -C old fetch $depth 1
+    git clone https://example.invalid/libplacebo.git libplacebo
+    git -C libplacebo submodule update --init --recursive $depth 1
'''),
        <int>[3, 5],
      );
      // CRLF 的文件：行原文不带 \r。
      expect(
        shallowHits('x.bat', 'git fetch $depth=1\r\n').single.line,
        'git fetch $depth=1',
      );
    });

    test('第三轮复审反例：借同一条语句里的 clone 过关的各种拼法', () {
      // (a) PowerShell 单行 if/else。
      expect(
        at(
          'x.ps1',
          'if (-not (Test-Path \$dst)) { git clone \$url \$dst } '
              'else { Invoke-Git -C \$Root fetch $depth=1 origin \$sha }\n',
        ),
        <int>[1],
      );
      // (b) CMake 多 COMMAND。
      expect(
        at('CMakeLists.txt', '''
execute_process(
  COMMAND git clone \${url} \${dst}
  COMMAND \${GIT_EXECUTABLE} -C \${CMAKE_SOURCE_DIR} fetch $depth=1 origin \${sha}
)
'''),
        <int>[3],
      );
      // (c) 多行的命令字符串表。
      expect(
        at('x.py', '''
for cmd in (
    f"git clone {url} {dst}",
    f"{GIT} -C {ROOT} fetch $depth=1 origin {sha}",
):
    run(cmd)
'''),
        <int>[3],
      );
      expect(
        at(
          'x.dart',
          "<String>['git clone u out', r'\"\$GIT\" fetch $depth=1 origin develop'];\n",
        ),
        <int>[1],
      );
      expect(
        at(
          'x.ps1',
          '@("git clone \$url \$dst", "\$GitExe -C \$Root fetch $depth=1 origin \$sha")\n',
        ),
        <int>[1],
      );
      // (d) 同一行两个带引号的实参。
      expect(
        at(
          'x.sh',
          'run "git clone \$u \$d" "\$GIT -C \$ROOT fetch $depth=1 origin develop"\n',
        ),
        <int>[1],
      );
    });

    test('前两轮复审反例：每一处带参数的行都算', () {
      for (final String body in <String>[
        // 认不出 git / 子命令的写法、缩写、别名、换仓库的选项与环境变量。
        '"\$GIT" fetch ${depth.substring(0, 5)}=1 origin x',
        'git "\$cmd" $depth=1',
        '/usr/bin/git fetch $depth=1',
        'git --attr-source clone fetch $depth=1 origin x',
        'git -c alias.clone=fetch clone $depth=1 origin x',
        'git --git-dir="\$ROOT/.git" clone $depth=1 u d',
        'GIT_DIR="\$ROOT/.git" git clone $depth=1 u d',
        // 命令替换 / 进程替换借外层的 clone。
        'git clone u "\$d" \$("\$GIT" fetch $depth=1)',
        'git clone u "\$d" `"\$GIT" fetch $depth=1`',
        'git clone u "\$d" <("\$GIT" fetch $depth=1)',
        'git clone a b && git fetch $depth=1',
        // clone 的「目标目录」其实是开发者的仓库。
        'git clone "\$url" "\$dst" --reference "\$ROOT"\n'
            'git -C "\$ROOT" fetch $depth=1 origin develop',
        'git clone "\$ROOT"\ngit -C "\$ROOT" fetch $depth=1 origin develop',
        'git clone "\$url" -b "\$X"\ngit -C "\$X" fetch $depth=1 origin develop',
        'git clone "\$url" "\$d"\nd="\$ROOT"\ngit -C "\$d" fetch $depth=1',
        // 「临时目录出身」的变量其实不是。
        'WORK="\${1:-\$(mktemp -d)}"\ngit -C "\$WORK" fetch $depth=1 origin x',
        'WORK="\$ROOT" # not mktemp\ngit -C "\$WORK" fetch $depth=1 origin x',
        // 「已经是浅克隆」的各种判断。
        'if [[ "\$($probe)" == true ]]; then\n  git fetch $depth=1 origin x\nfi',
        'if [[ ! "\$($probe)" == true ]]; then\n  git fetch $depth=1 origin x\nfi',
        'if [[ "\$($probe)" == true ]]; then :; else\n  git fetch $depth=1\nfi',
        's="\$($probe)"\nif [ "\$s" = true -o -n "\$CI" ]; then\n'
            '  git fetch $depth=1\nfi',
        'if [[ "\$($probe)" == trueish ]]; then\n  git fetch $depth=1 origin x\nfi',
        "if (sh('$probe') === 'true') {\n  log('x');\n}\n"
            "execSync('git fetch $depth=1 origin x');",
      ]) {
        expect(at('x.sh', '$body\n'), hasLength(1), reason: body);
      }
    });

    test('直接碰浅边界文件（含拼路径、单独成行的字面量、先 cd 再写裸文件名）', () {
      for (final String line in <String>[
        'echo "\$sha" > .git/$boundaryName',
        'rm "\$(git rev-parse --git-path $boundaryName)"',
        'rm "\$(git rev-parse --git-dir)/$boundaryName"',
        "File(p.join(dir.path, '.git', '$boundaryName'));",
        "'$boundaryName',",
        '"$boundaryName"',
        'cd .git && echo "\$sha" > $boundaryName',
        'del %GIT_DIR%\\$boundaryName',
        '# 写 .git 下的 $boundaryName 文件',
        // 认不出是不是 .git 下的那个：一个恰好同名的目录 / 字面量也算，登记。
        "final Directory repo = clone('$boundaryName', depth: 1);",
      ]) {
        expect(only(line), 1, reason: line);
      }
      expect(
        shallowHits('x.sh', 'rm .git/$boundaryName\n').single.what,
        boundaryFileWhat,
      );
    });
  });

  test('扫描面的排除只有 Markdown，且 .claude/ 下的 Markdown 不享受', () {
    expect(isNotExecuted('docs/agent/build.md'), isTrue);
    expect(isNotExecuted('README.MD'), isTrue);
    expect(isNotExecuted('.claude/agents/scout.md'), isFalse);
    expect(isNotExecuted('third_party/m_extension_server/UPSTREAM'), isFalse);
    expect(isNotExecuted('tool/x.sh'), isFalse);
    expect(isNotExecuted('notes.txt'), isFalse);
  });

  group('对照共享实现与登记', () {
    const String listed = 'tool/own.sh';
    const String ownLine = 'git -C "\$WORK" fetch -q $depth=1 origin x';
    const String cloneLine = 'git clone $depth 1 https://example.invalid/a d';
    List<String> check(
      Map<String, String> files, {
      List<Reviewed> reviewed = const <Reviewed>[],
      Set<String>? scanned,
    }) => unreviewedProblems(
      <ShallowHit>[
        for (final MapEntry<String, String> e in files.entries)
          ...shallowHits(e.key, e.value),
      ],
      reviewed,
      scannedPaths: scanned ?? files.keys.toSet(),
    );
    Reviewed entry({int count = 1, String line = ownLine}) => Reviewed(
      listed,
      line,
      ReviewedKind.ownRepository,
      '测试用：目标是脚本自己建的仓库',
      count: count,
    );
    const String sharedBody =
        'if [[ "\$($probe)" == "true" ]]; then\n'
        '  git fetch --quiet $depth=1 "\$remote" "\$want"\n'
        'else\n'
        '  git fetch --quiet "\$remote" "\$want"\n'
        'fi\n';

    test('共享实现里那一行、登记过的那一行 -> 通过', () {
      expect(
        check(
          <String, String>{
            sharedImplementation: sharedBody,
            listed: '$ownLine\n',
          },
          reviewed: <Reviewed>[entry()],
        ),
        isEmpty,
      );
    });

    test('没登记的一律红：clone、别的工具、注释也一样；登记了才过', () {
      for (final String line in <String>[
        cloneLine,
        'ostree pull $depth=5 live',
        '# git fetch $depth=1',
        'walk(node, $depth, visited);',
      ]) {
        expect(
          check(<String, String>{listed: '$line\n'}).single,
          startsWith('$listed:1: $line'),
          reason: line,
        );
        expect(
          check(
            <String, String>{listed: '  $line  \n'},
            reviewed: <Reviewed>[entry(line: line)],
          ),
          isEmpty,
          reason: line,
        );
      }
    });

    test('登记里的占位符：去掉之后与原文逐字比对', () {
      final List<Reviewed> marked =
          reviewedIn(listed, ReviewedKind.newDirectory, '测试用', <String, int>{
            cloneLine.replaceFirst('--', '-$reviewedMark-'): 1,
            "'shal${reviewedMark}low',": 2,
          });
      expect(marked.first.line, cloneLine);
      expect(marked.first.line, isNot(contains(reviewedMark)));
      expect(marked.last.count, 2);
      expect(
        check(<String, String>{
          listed: "$cloneLine\n'$boundaryName',\n  '$boundaryName',\n",
        }, reviewed: marked),
        isEmpty,
      );
    });

    test('共享实现以外的同一写法 -> 红；共享实现里多一行（含注释）/ 没有 -> 红', () {
      expect(
        check(<String, String>{'tool/other.sh': sharedBody}),
        hasLength(1),
      );
      expect(
        check(<String, String>{
          sharedImplementation: '$sharedBody\ngit pull $deepen=1\n',
        }).single,
        contains('现在是 2 行'),
      );
      expect(
        check(<String, String>{
          sharedImplementation: '# 浅克隆里带 $depth=1 取\n$sharedBody',
        }).single,
        contains('现在是 2 行'),
      );
      expect(
        check(<String, String>{
          sharedImplementation: 'git fetch origin x\n',
        }).single,
        contains('现在是 0 行'),
      );
      // 那唯一的一行必须是浅取参数，不能是手写边界文件。
      expect(
        check(<String, String>{
          sharedImplementation: 'echo x > .git/$boundaryName\n',
        }).single,
        contains('现在是 1 行'),
      );
    });

    test('登记只盖钉死的那一行那几次：改写、多一处、少一处、挪到别的文件都红', () {
      expect(
        check(
          <String, String>{
            listed: '${ownLine.replaceFirst('\$WORK', '\$ROOT')}\n',
          },
          reviewed: <Reviewed>[entry()],
        ),
        hasLength(2), // 新写法没登记 + 登记的那一行不在了
      );
      expect(
        check(
          <String, String>{listed: '$ownLine\n  $ownLine\n'},
          reviewed: <Reviewed>[entry()],
        ).single,
        contains('登记的是 1 处，现在是 2 处'),
      );
      expect(
        check(
          <String, String>{listed: '$ownLine\n'},
          reviewed: <Reviewed>[entry(count: 2)],
        ).single,
        contains('登记的是 2 处，现在是 1 处'),
      );
      expect(
        check(
          <String, String>{listed: ':\n'},
          reviewed: <Reviewed>[entry()],
        ).single,
        contains('已经不在了'),
      );
      expect(
        check(
          <String, String>{'tool/elsewhere.sh': '$ownLine\n', listed: ':\n'},
          reviewed: <Reviewed>[entry()],
        ),
        hasLength(2),
      );
      // 登记一行根本不带浅取参数的原文：对不上，红。
      expect(
        check(
          <String, String>{listed: 'git fetch origin x\n'},
          reviewed: <Reviewed>[entry(line: 'git fetch origin x')],
        ).single,
        contains('已经不在了'),
      );
    });

    test('过期 / 重复 / 没理由 / 带首尾空白的登记 -> 红', () {
      expect(
        check(
          <String, String>{'tool/a.sh': ':\n'},
          reviewed: <Reviewed>[entry()],
        ).single,
        contains('已经不存在'),
      );
      expect(
        check(
          <String, String>{listed: '$ownLine\n$ownLine\n'},
          reviewed: <Reviewed>[entry(), entry()],
        ).single,
        contains('重复'),
      );
      expect(
        check(
          <String, String>{listed: '$ownLine\n'},
          reviewed: <Reviewed>[
            const Reviewed(listed, ownLine, ReviewedKind.ownRepository, ' '),
          ],
        ).single,
        contains('缺理由'),
      );
      expect(
        check(
          <String, String>{listed: '$ownLine\n'},
          reviewed: <Reviewed>[entry(line: ' $ownLine')],
        ),
        contains(contains('去掉首尾空白')),
      );
      expect(
        check(
          <String, String>{sharedImplementation: sharedBody},
          reviewed: <Reviewed>[
            const Reviewed(
              sharedImplementation,
              'git fetch --quiet $depth=1 "\$remote" "\$want"',
              ReviewedKind.ownRepository,
              'x',
            ),
          ],
        ),
        isNotEmpty,
      );
    });
  });

  group('全仓', () {
    final Directory? found = findRepositoryRoot(Directory.current);
    if (found == null) {
      fail('找不到仓库根（从 ${Directory.current.path} 向上）');
    }
    final Directory root = found;
    // 全仓只扫一次，下面几条共用。
    late final RepositoryScan scan = scanRepository(root);

    test('被追踪的文件只在共享实现与逐行登记过的地方出现浅取参数', () {
      expectScanScale(
        scan.scannedPaths.length,
        what: '被追踪的文本文件',
        atLeast: 18000,
        measured: 23271,
      );
      expectScanScale(
        scan.hits.length,
        what: '带浅取参数的行',
        atLeast: 40,
        measured: 53,
      );
      expect(scan.failures, isEmpty, reason: '\n${scan.failures.join('\n\n')}');
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('登记合计与 reviewedTotal 相等；失败提示讲的是同一套做法', () {
      expect(
        reviewedLines.fold<int>(0, (int sum, Reviewed r) => sum + r.count),
        reviewedTotal,
      );
      // 提示里点名的两处就是作者要改的两处，名字对得上源码。
      final String source = File(
        '${root.path}/$guardSource',
      ).readAsStringSync();
      for (final String name in <String>['reviewedLines', 'reviewedTotal']) {
        expect(howToResolve, contains(name));
        expect(
          RegExp(
            '^(?:const|final) [\\w<>]+ $name =',
            multiLine: true,
          ).hasMatch(source),
          isTrue,
          reason: '$guardSource 里没有顶层的 $name',
        );
      }
      expect(howToResolve, contains(guardSource));
      expect(howToResolve, contains(sharedImplementation));
    });

    // ---- 触发面与扫描面对齐 ------------------------------------------------

    test('CI：history-guard.yml 对每条 PR / 每次推送无条件跑本守卫（没有路径过滤）', () {
      final String yml = File(
        '${root.path}/.github/workflows/history-guard.yml',
      ).readAsStringSync();
      final YamlMap workflow = loadYaml(yml) as YamlMap;
      final YamlMap triggers = workflow['on'] as YamlMap;
      for (final String event in <String>['pull_request', 'push']) {
        expect(triggers[event]['branches'], <String>['main', 'develop']);
      }
      for (final YamlMap trigger in triggers.values.whereType<YamlMap>()) {
        for (final String filter in <String>[
          'paths',
          'paths-ignore',
          'branches-ignore',
        ]) {
          expect(
            trigger.containsKey(filter),
            isFalse,
            reason:
                '守卫扫的是全仓被追踪文件：history-guard.yml 的触发不许带 $filter，'
                '否则有的改动 PR 上不跑、合并后才红',
          );
        }
      }

      // 默认三种事件都在；closed 只为撤掉旧 run，不跑 job。
      expect(triggers['pull_request']['types'], <String>[
        'opened',
        'synchronize',
        'reopened',
        'closed',
      ]);

      // 跑守卫的那个 job：无条件、失败即红、跑的就是那份实现。
      final YamlMap job = workflow['jobs']['no-old-history'] as YamlMap;
      final List<YamlMap> steps = (job['steps'] as YamlList).cast<YamlMap>();
      expect(steps.map((YamlMap s) => s['run']), contains('dart $guardSource'));
      for (final YamlMap item in [job, ...steps]) {
        expect(item.containsKey('continue-on-error'), isFalse);
        expect(item.containsKey('needs'), isFalse);
        expect(item['run'] ?? '', isNot(contains('|| true')));
      }
      // 共用检出。历史、密钥和浅克隆检查互不依赖，后面的账本步骤可按变更选跑。
      final CiJob parsed = parseCiWorkflow(
        'history-guard.yml',
        yml,
      ).jobs.single;
      expect(parsed.id, 'no-old-history');
      expect(parsed.condition, r"${{ github.event.action != 'closed' }}");
      final YamlMap checkout = steps.singleWhere(
        (YamlMap step) =>
            (step['uses'] as String?)?.startsWith('actions/checkout@') ?? false,
      );
      expect(checkout['with']['fetch-depth'], 0);
      expect(checkout['with']['persist-credentials'], isFalse);
      expect(parsed.sequence.first.id, 'history_checkout');
      expect(parsed.sequence.first.condition, isNull);
      final CiStep sdk = parsed.sequence.singleWhere(
        (CiStep step) => step.id == 'shallow_sdk',
      );
      expect(sdk.uses, startsWith('dart-lang/setup-dart@'));
      expect(
        sdk.condition,
        contains("!cancelled() && steps.history_checkout.outcome == 'success'"),
      );
      final CiStep guard = parsed.sequence.singleWhere(
        (CiStep step) => step.script.join('').trim() == 'dart $guardSource',
      );
      expect(
        guard.condition,
        contains("!cancelled() && steps.shallow_sdk.outcome == 'success'"),
      );
      for (final CiStep step in <CiStep>[sdk, guard]) {
        expect(step.selection, isNull, reason: step.name);
      }
    });

    test('本地预检 / 快门：本文件声明的触发 glob 盖得住扫描面里的每一个文件', () {
      final List<RegExp> globs = <RegExp>[
        for (final String glob in extractDeclaredTriggerGlobs(
          File('${root.path}/$guardTest').readAsStringSync(),
        ))
          globToRegExp(glob),
      ];
      expect(globs, isNotEmpty, reason: '$guardTest 没有触发声明');
      final List<String> uncovered = <String>[
        for (final String path in scan.scannedPaths)
          if (!globs.any((RegExp glob) => glob.hasMatch(path))) path,
      ];
      expect(
        uncovered,
        isEmpty,
        reason:
            '守卫会扫这 ${uncovered.length} 个文件，但改它们时 tool/pre_push_check.dart '
            '选不中本文件（前几个：${uncovered.take(5).join('、')}）——触发声明要跟着'
            '扫描面走',
      );
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('扫描面随手抽几类：代码文件也在面里，所以触发不能只认脚本类型', () {
      for (final String path in <String>[
        guardSource,
        guardTest,
        sharedImplementation,
        '.github/workflows/history-guard.yml',
        'pubspec.yaml',
      ]) {
        expect(scan.scannedPaths, contains(path));
      }
      for (final String suffix in <String>[
        '.dart', '.js', '.cpp', '.h', '.kt', '.rs', '.json', '.yml', //
        '.sh', '.ps1', '.py', '.patch', '.cmake', '.gradle', '.swift',
      ]) {
        expect(
          scan.scannedPaths.any((String path) => path.endsWith(suffix)),
          isTrue,
          reason: '扫描面里一个 $suffix 都没有',
        );
      }
    }, timeout: const Timeout(Duration(minutes: 5)));
  });
}
