// 守卫：仓库里的脚本不得把一个完整克隆变成浅克隆。
//
// 背景（真实事故，2026-11-28）：packages/fushi_lints/tool/ci_gate.sh 为了在 CI 的
// 浅克隆里拿到基线提交，无条件执行带 depth 的 fetch。同一个脚本在开发者本机也
// 跑，而在完整克隆里带 depth 的 fetch 会写 .git 下的 shallow 文件、把历史在那个
// 提交处截断。本机的 .git 是主 checkout 与全部 worktree 共用的，于是所有并行会话的
// rev-list --count（发布序号）、merge-base、rebase --onto、blame 一起坏掉。
//
// 扫描面：`git ls-files` 列出的**全部**被追踪文件（不是目录白名单，也不是扩展名
// 白名单——新建一个目录、换一种脚本类型都自动在面里）。只排除 [_notExecuted] 里
// 逐条写了理由的「不会被执行的散文」，二进制文件按内容（前 8 KiB 里有 NUL）跳过。
//
// 判据：每一处「浅取」（depth / shallow-since / shallow-exclude / deepen /
// update-shallow 参数，含 git 认的唯一前缀缩写；以及直接碰 .git 下的 shallow 文件）
// 必须属于下面三种之一，否则红——
//
//   1. 新建仓库：管着这个参数的命令是 `git clone`。「管着」= 同一条语句里、参数
//      前面最近的那个 `git`，中间没有命令分隔符；`clone` 必须是它的子命令（`git`
//      及其 -C / -c 等全局选项之后的第一个词）。行里别处出现单词 clone（注释、
//      变量名、路径）不算。
//   2. 脚本自己建的仓库：命令带 `-C <目录>`，而同一个文件前面有一条 `git clone`
//      把**最后一个位置参数**写成同一个 `<目录>`（克隆进已有的非空目录会失败，所以
//      那个目录确实是这次克隆建出来的）；或者前面对同一个 `<目录>` 做过 `git init`，
//      且 `<目录>` 是一个只从 mktemp 之类的临时目录赋值的变量（对已有仓库 `git init`
//      是空操作，证明不了什么）。
//   3. 受「已经是浅克隆」的判断管着：shell 里，这一处位于一个 `if` / `elif` 的
//      「真」分支内，而那个条件拿 `rev-parse --is-shallow-repository` 的结果（或只
//      从它赋值的变量）与 true 比较。探针只是在文件前面出现过、写在别的 workflow
//      step 里、或这一处在 else 分支里，都不算。
//
// 不带 `-C` 的命令操作的是「当前仓库」——也就是开发者的仓库，只能走 3。认不出是
// 什么命令的（没有 `git` 字样、子命令是变量、参数表拆成几条语句拼）一律按 fetch
// 处理：宁可红，让人把它写成认得出的形状。
//
// 挡不住的（都是蓄意构造，靠评审）：把参数名本身拆开拼（`--$x=1`）；先 cd 进一个
// 不是仓库的子目录再取（git 会向上找到开发者的仓库）；经 libgit2 / GitPython 之类
// 的库而不是 git 命令行取（本仓目前没有这种用法）。actions/checkout 的 fetch-depth
// 是 runner 上新建的克隆，不在本守卫范围。
//
// 行为层面的守卫（真的起 git 仓库跑脚本、量跑完是否仍非浅）在
// packages/fushi_lints/test/resolve_base_test.dart。
//
// 纯 dart:io，不依赖 Flutter 运行时。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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

// ---------------------------------------------------------------------------
// 扫描面
// ---------------------------------------------------------------------------

/// 不进扫描面的被追踪文件：不会被任何东西执行的散文。键以 `*.` 开头的按后缀，
/// 其余是仓库相对路径。**不是**「第三方目录整个跳过」——收进来的第三方脚本照扫
/// （它们的构建脚本同样在开发者的克隆里跑）。每条都要有理由，且必须还盖得住至少
/// 一个被追踪文件（过期条目红）。
const Map<String, String> _notExecuted = <String, String>{
  '*.md': 'Markdown 文档：讲事故经过、教人别这么写时必然要提到这些参数；不被执行',
  'third_party/m_extension_server/UPSTREAM':
      '第三方源码的来源说明（散文）：记录当初是怎么把上游那一个提交取下来的；不被执行',
};

bool _coveredBy(String key, String path) => key.startsWith('*.')
    ? path.toLowerCase().endsWith(key.substring(1))
    : path == key;

bool _isNotExecuted(String path) =>
    _notExecuted.keys.any((String key) => _coveredBy(key, path));

/// 直接读写 .git 下 shallow 文件、又没法用上面三条判据机械证明无害的地方：
/// 路径 -> （出现次数，为什么无害）。次数是钉死的：多一处、少一处都红，新写的
/// 一处必须过评审才能进来。
const Map<String, ({int count, String reason})> _reviewedShallowFileUses =
    <String, ({int count, String reason})>{
      'fushi/test/build/release_sequence_floor_guard_test.dart': (
        count: 2,
        reason:
            '一处只读：读当前仓库的 shallow 边界，判断 HEAD 的提交数有没有被截断；'
            '一处写：写的是测试自己在系统临时目录里 git init 出来的仓库，用来造浅历史场景',
      ),
    };

/// 扫描面必须盖得住的位置（前缀 -> 至少要有这么多个被追踪文件进了扫描面）。
/// 它们是会在开发者的克隆里跑脚本的地方；任何一处塌成零，说明枚举坏了。
const Map<String, int> _surfaceProbes = <String, int>{
  '.github/workflows/': 20,
  '.github/actions/': 10,
  'tool/': 100,
  'tools/': 100,
  'script/': 1,
  'ci/': 2,
  'services/': 50,
  'native/': 1000,
  'third_party/': 1000,
  'fushi/tool/': 50,
  'fushi/macos/': 20,
  'fushi/ios/': 20,
  'fushi/android/': 20,
  'fushi/windows/': 20,
  'fushi/linux/': 5,
  'fushi/integration_test/support/': 2,
  'fushi/lib/': 1000,
  'fushi/test/': 1000,
  'packages/fushi_server/docker/': 2,
  'packages/fushi_lints/tool/': 3,
};

/// `git ls-files` 列出的全部被追踪文件（仓库相对路径，`/` 分隔）。子模块指针
/// （mode 160000）不是文件，不算。
List<String> _trackedFiles(Directory root) {
  final ProcessResult r = Process.runSync(
    'git',
    <String>['ls-files', '-s', '-z'],
    workingDirectory: root.path,
    stdoutEncoding: utf8,
  );
  if (r.exitCode != 0) {
    fail('git ls-files 失败（${r.exitCode}）：${r.stderr}');
  }
  final List<String> out = <String>[];
  for (final String entry in (r.stdout as String).split('\x00')) {
    final int tab = entry.indexOf('\t');
    if (tab < 0) continue;
    if (entry.startsWith('160000 ')) continue;
    out.add(entry.substring(tab + 1));
  }
  return out;
}

/// 读成文本；二进制返回 null。UTF-16（带 BOM 的 .ps1 / .bat）照样解出来，
/// 不合法的 UTF-8 字节（本地代码页的 .bat）替换掉而不是整个文件跳过。
String? _readText(File file) {
  final Uint8List bytes = file.readAsBytesSync();
  if (bytes.length >= 2) {
    final bool le = bytes[0] == 0xFF && bytes[1] == 0xFE;
    final bool be = bytes[0] == 0xFE && bytes[1] == 0xFF;
    if (le || be) {
      final StringBuffer sb = StringBuffer();
      for (int i = 2; i + 1 < bytes.length; i += 2) {
        sb.writeCharCode(
          le ? bytes[i] | bytes[i + 1] << 8 : bytes[i] << 8 | bytes[i + 1],
        );
      }
      return sb.toString();
    }
  }
  final int head = bytes.length < 8192 ? bytes.length : 8192;
  for (int i = 0; i < head; i++) {
    if (bytes[i] == 0) return null;
  }
  return utf8.decode(bytes, allowMalformed: true);
}

// ---------------------------------------------------------------------------
// 判据
// ---------------------------------------------------------------------------

/// 会改写「仓库浅不浅」的 git 参数全名。针拆开拼，免得本文件自己被扫到。
const List<String> _fullNames = <String>[
  '${'dep'}th',
  '${'dee'}pen',
  '${'shallow'}-since',
  '${'shallow'}-exclude',
  'update-${'shallow'}',
];

/// 候选：这些全名的任意前缀（git 的选项解析认唯一前缀，`--dep=1` 就是 depth）。
final RegExp _flagCandidate = RegExp(
  '--((?:${'de'}p|${'de'}e|${'shal'}low-|update-${'s'})[a-z-]*)(?![\\w-])',
);

/// 候选名对应的全名；有歧义 / 不是前缀返回 null。
String? _canonical(String name) {
  final List<String> hits = _fullNames
      .where((String full) => full.startsWith(name))
      .toList();
  return hits.length == 1 ? hits.single : null;
}

/// depth 参数必须带值，后面直接跟运算符 / 语句结尾的是代码里的自减
/// （`--depth == 0`、`--depth;`），不是命令行参数。
final RegExp _decrementTail = RegExp(r'\s*(?:[;)\]<>!]|==)');

/// 直接碰 .git 下的 shallow 文件（手写 / 手删它同样改变仓库的浅 / 深状态）。
final RegExp _shallowFile = RegExp(
  '\\.git[/\\\\]+${'shal'}low\\b|--git-path[\\s\'",]+${'shal'}low\\b',
);

/// 「已经是浅克隆」的判断。
const String _shallowProbe = '--is-shallow-${'repository'}';

/// 整行注释。`*` 只认块注释的续行（` * 文字` / ` */`），不认 `*args` 这种代码。
final RegExp _comment = RegExp(
  r'^\s*(#|//|\*(?:\s|/|$)|::|rem\s)',
  caseSensitive: false,
);

/// 命令位置上的 `git`：前面不是路径 / 域名 / 变量的一部分，后面不是 `.git` 之类。
final RegExp _gitToken = RegExp(r'(?<![\w./\\$-])git(?:\.exe)?(?![\w.-])');

/// 命令分隔符：隔开之后前面那个 `git` 就管不着后面的参数了。
final RegExp _separator = RegExp(r';|&&|\|\||\||(?<![>&\d])&(?![&>\d])|\n');

/// 自己也有同名参数、但不是 git 的命令（命令词 -> 为什么不算）。只认命令词本身，
/// 语句里别处出现这个词不算。
const Map<String, String> _nonGitTools = <String, String>{
  'ostree': 'ostree pull 的 depth 是 OSTree 仓库的提交深度，与 git 仓库无关',
};

/// 续行 / 多行参数表怎么并成一条语句。
enum _Family {
  /// shell 一类：只有行尾续行符才并（括号多半是子 shell，里面一行是一条命令）。
  shell,

  /// 有括号参数表的语言：未闭合的 `(` / `[` 也并。
  bracket,
}

const Set<String> _bracketExts = <String>{
  'dart', 'py', 'js', 'mjs', 'cjs', 'ts', 'tsx', 'jsx', 'json', //
  'ps1', 'psm1', 'psd1', 'kts', 'gradle', 'rb', 'swift', 'kt', 'java', //
  'rs', 'go', 'cs', 'c', 'cc', 'cpp', 'cxx', 'h', 'hpp', 'cmake',
};

String _extOf(String path) {
  final String base = path.substring(path.lastIndexOf('/') + 1).toLowerCase();
  final int dot = base.lastIndexOf('.');
  return dot <= 0 ? '' : base.substring(dot + 1);
}

_Family _familyOf(String path) {
  final String base = path.substring(path.lastIndexOf('/') + 1);
  if (base == 'CMakeLists.txt' || base == 'Podfile') return _Family.bracket;
  return _bracketExts.contains(_extOf(path)) ? _Family.bracket : _Family.shell;
}

/// 一条语句：并掉续行后的文本，以及它在原文件里的起止行（0 起）。
class _Statement {
  _Statement(this.text, this.lineStarts, this.firstLine);

  final String text;

  /// 第 k 个物理行在 [text] 里的起始偏移。
  final List<int> lineStarts;
  final int firstLine;

  int lineOf(int offset) {
    int k = 0;
    while (k + 1 < lineStarts.length && lineStarts[k + 1] <= offset) {
      k++;
    }
    return firstLine + k;
  }
}

/// 一行里未闭合的 `(` / `[` 净数（引号里的不算）。
int _bracketDelta(String line) {
  int delta = 0;
  String? quote;
  for (int i = 0; i < line.length; i++) {
    final String c = line[i];
    if (quote != null) {
      if (c == r'\') {
        i++;
      } else if (c == quote) {
        quote = null;
      }
      continue;
    }
    if (c == '"' || c == "'") {
      quote = c;
    } else if (c == '(' || c == '[') {
      delta++;
    } else if (c == ')' || c == ']') {
      delta--;
    }
  }
  return delta;
}

/// 多行参数表最多并这么多行；超过就当它不是参数表（一个 60 行的测试体不是一条命令）。
const int _maxJoin = 60;

List<_Statement> _statements(List<String> lines, String path) {
  final _Family family = _familyOf(path);
  final String ext = _extOf(path);
  final RegExp continuation = switch (ext) {
    'ps1' || 'psm1' || 'psd1' => RegExp(r'[`\\]\s*$'),
    'bat' || 'cmd' => RegExp(r'\^\s*$'),
    _ => RegExp(r'\\\s*$'),
  };
  final List<_Statement> out = <_Statement>[];
  int i = 0;
  while (i < lines.length) {
    if (_comment.hasMatch(lines[i])) {
      i++;
      continue;
    }
    final StringBuffer text = StringBuffer();
    final List<int> starts = <int>[];
    int balance = 0;
    int j = i;
    bool closed = false;
    while (j < lines.length && j - i < _maxJoin) {
      String line = lines[j];
      if (j > i && _comment.hasMatch(line)) line = '';
      final bool continued = continuation.hasMatch(line);
      if (continued) line = line.replaceFirst(continuation, '');
      starts.add(text.length);
      text
        ..write(line)
        ..write(' ');
      if (family == _Family.bracket) balance += _bracketDelta(line);
      j++;
      if (!continued && balance <= 0) {
        closed = true;
        break;
      }
    }
    if (!closed && j - i > 1) {
      // 没并出一条完整的语句：这一行单独成句，下一行重新开始。
      final String first = lines[i].replaceFirst(continuation, '');
      out.add(_Statement('$first ', <int>[0], i));
      i++;
      continue;
    }
    out.add(_Statement(text.toString(), starts, i));
    i = j;
  }
  return out;
}

/// 一条 git 命令：全局选项里的 `-C <目录>`、子命令、子命令之后的词。
class _GitCommand {
  _GitCommand(this.dashC, this.sub, this.rest, this.end);

  final String? dashC;

  /// 子命令；认不出（变量、缺失）为 null。
  final String? sub;
  final List<String> rest;

  /// 这条命令在语句文本里的结束偏移。
  final int end;

  /// 最后一个位置参数（不以 `-` 开头的词）。
  String? get lastPositional {
    for (final String t in rest.reversed) {
      if (!t.startsWith('-')) return t;
    }
    return null;
  }
}

/// 带一个独立取值的 git 全局选项。
const Set<String> _globalWithValue = <String>{
  '-C',
  '-c',
  '--git-dir',
  '--work-tree',
  '--namespace',
  '--config-env',
};

final RegExp _typeArgs = RegExp(r'<[\w?., ]+>(?=\s*\[)');
final RegExp _redirect = RegExp(r'^\d*[<>]');
final RegExp _wrapping = RegExp(r'''['"(),\[\]{}@]''');

/// 去掉引号 / 括号 / 逗号，`${X}` 与 `$X` 归成同一个写法。
String _clean(String token) => token.replaceAll(_wrapping, '');

/// 解析 [text] 里从 [git]（[_gitToken] 的一次匹配）开始的那条命令。
_GitCommand _parseGit(String text, RegExpMatch git) {
  int end = text.length;
  final Iterable<RegExpMatch> separators = _separator.allMatches(text, git.end);
  if (separators.isNotEmpty) end = separators.first.start;
  // `git(...)`：是一个叫 git 的辅助函数，实参怎么对应到命令行这里看不出来。
  if (git.end < text.length && text[git.end] == '(') {
    return _GitCommand(null, null, const <String>[], end);
  }
  // 命令写在参数表里（["git", "clone", …]）：到包住它的那个括号闭合为止。
  int depth = 0;
  for (int i = git.end; i < end; i++) {
    final String c = text[i];
    if (c == '(' || c == '[') {
      depth++;
    } else if (c == ')' || c == ']') {
      depth--;
      if (depth < 0) {
        end = i;
        break;
      }
    }
  }
  final List<String> tokens = text
      .substring(git.end, end)
      .replaceAll(_typeArgs, '')
      .split(RegExp(r'[\s,]+'))
      .where((String t) => !_redirect.hasMatch(t))
      .map(_clean)
      .where((String t) => t.isNotEmpty)
      .toList();
  String? dashC;
  String? sub;
  int i = 0;
  while (i < tokens.length) {
    final String t = tokens[i];
    if (_globalWithValue.contains(t)) {
      if (t == '-C' && i + 1 < tokens.length) dashC = tokens[i + 1];
      i += 2;
    } else if (t.startsWith('-')) {
      i++;
    } else {
      if (RegExp(r'^[a-z][a-z0-9-]*$').hasMatch(t)) sub = t;
      i++;
      break;
    }
  }
  return _GitCommand(dashC, sub, tokens.sublist(i), end);
}

/// 管着 [offset] 处那个参数的 git 命令：语句里它前面最近的 `git`，且两者之间
/// 没有命令分隔符。没有则 null。
_GitCommand? _governingGit(String text, int offset) {
  RegExpMatch? last;
  for (final RegExpMatch m in _gitToken.allMatches(text)) {
    if (m.end > offset) break;
    last = m;
  }
  if (last == null) return null;
  final _GitCommand cmd = _parseGit(text, last);
  return cmd.end > offset ? cmd : null;
}

const Set<String> _commandPrefixes = <String>{
  'if', 'then', 'else', 'elif', 'do', 'while', 'until', '!', '-', '+', //
  'run:', 'sudo', 'exec', 'time', 'env', 'call',
};

/// [offset] 所在那条命令的命令词（去路径、去 .exe）。
String _commandWord(String text, int offset) {
  int start = 0;
  for (final RegExpMatch m in _separator.allMatches(text)) {
    if (m.end > offset) break;
    start = m.end;
  }
  for (final String raw
      in text.substring(start, offset).trim().split(RegExp(r'\s+'))) {
    final String t = _clean(raw);
    if (t.isEmpty || _commandPrefixes.contains(t)) continue;
    if (RegExp(r'^\w+=').hasMatch(t)) continue;
    final String base = t.split(RegExp(r'[/\\]')).last;
    return base.toLowerCase().endsWith('.exe')
        ? base.substring(0, base.length - 4)
        : base;
  }
  return '';
}

final RegExp _tempSource = RegExp(
  r'mktemp|mkdtemp|createTemp|GetTempPath|GetTempFileName|New-TemporaryFile',
);

/// [dir] 是一个变量，且 [before] 里对它的每一次赋值都取自临时目录。
bool _isTempVariable(String dir, List<String> before) {
  final RegExpMatch? name = RegExp(r'^\$(?:env:)?(\w+)$').firstMatch(dir);
  if (name == null) return false;
  final RegExp assign = RegExp(
    '^\\s*(?:export\\s+|local\\s+|readonly\\s+|\\\$)?'
    '${RegExp.escape(name[1]!)}\\s*=(?!=)',
  );
  final List<String> assigns = before
      .where((String l) => !_comment.hasMatch(l) && assign.hasMatch(l))
      .toList();
  return assigns.isNotEmpty && assigns.every(_tempSource.hasMatch);
}

/// 判据 2：[dir] 是脚本自己在前面建出来的仓库。
bool _ownedByScript(
  String dir,
  Iterable<_Statement> before,
  List<String> linesBefore,
) {
  for (final _Statement s in before) {
    for (final RegExpMatch m in _gitToken.allMatches(s.text)) {
      final _GitCommand cmd = _parseGit(s.text, m);
      if (cmd.sub == 'clone' && cmd.lastPositional == dir) return true;
      if (cmd.sub == 'init' &&
          (cmd.dashC == dir || cmd.lastPositional == dir) &&
          _isTempVariable(dir, linesBefore)) {
        return true;
      }
    }
  }
  return false;
}

final RegExp _ifOpen = RegExp(
  r'(?:^|;|&&|\|\||\bthen\b|\bdo\b|\belse\b)\s*if\s',
);
final RegExp _fiClose = RegExp(r'(?:^|;)\s*fi\b');
final RegExp _elseLine = RegExp(r'^\s*else\b');
final RegExp _elifLine = RegExp(r'^\s*elif\s');
final RegExp _stepStart = RegExp(r'^\s*(?:-\s+)?run:');

/// 判据 3：第 [at] 行位于一个「探针 == true」的 `if` / `elif` 真分支里（shell）。
/// [scopeStart]：workflow 里是所在 step 的 `run:` 行，脚本里是 0——探针与它的
/// 变量必须在这个范围内。
bool _probeGoverns(List<String> lines, int at, int scopeStart) {
  // 只从探针赋值的变量。
  final RegExp assign = RegExp(
    r'^\s*(?:export\s+|local\s+|readonly\s+)?(\w+)=',
  );
  final Map<String, bool> fromProbe = <String, bool>{};
  for (int j = scopeStart; j < at; j++) {
    final String l = lines[j];
    if (_comment.hasMatch(l)) continue;
    final RegExpMatch? m = assign.firstMatch(l);
    if (m == null) continue;
    fromProbe[m[1]!] = (fromProbe[m[1]!] ?? true) && l.contains(_shallowProbe);
  }
  final List<String> probeVars = <String>[
    for (final MapEntry<String, bool> e in fromProbe.entries)
      if (e.value) e.key,
  ];

  bool qualifies(int j) {
    // 条件可能折成几行，取到 then 为止。
    final StringBuffer sb = StringBuffer();
    for (int k = j; k < at && k < j + 6; k++) {
      sb.write('${lines[k]} ');
      if (RegExp(r'\bthen\b').hasMatch(lines[k])) break;
    }
    final String cond = sb.toString();
    final bool refersProbe =
        cond.contains(_shallowProbe) ||
        probeVars.any(
          (String v) => RegExp('\\\$(?:$v\\b|\\{$v\\})').hasMatch(cond),
        );
    return refersProbe &&
        RegExp(r'''==?\s*["']?true["']?''').hasMatch(cond) &&
        !RegExp(r'!=|-ne\b|\bfalse\b|\|\||(?:if|elif)\s+!').hasMatch(cond);
  }

  int depth = 0;
  for (int j = at - 1; j >= scopeStart; j--) {
    final String l = lines[j];
    if (_comment.hasMatch(l)) continue;
    depth += _fiClose.allMatches(l).length;
    final int opens = _ifOpen.allMatches(l).length;
    if (depth > 0) {
      depth = depth > opens ? depth - opens : 0;
      continue;
    }
    if (_elseLine.hasMatch(l)) {
      // 这一处在某个 if 的 else 分支里：那个 if 证明不了什么，跳到它外面接着找。
      depth = 1;
    } else if (_elifLine.hasMatch(l)) {
      if (qualifies(j)) return true;
      depth = 1;
    } else if (opens > 0) {
      if (qualifies(j)) return true;
    }
  }
  return false;
}

const String _shallowFileWhat = '直接碰 shallow 文件';

/// 一次扫描的结果。
class _Scan {
  /// 算作浅取的出现次数（含合规的）。
  int occurrences = 0;
  final List<String> problems = <String>[];

  /// 直接碰 shallow 文件且没被三条判据放行的次数（[problems] 里也有它们）。
  int shallowFileProblems = 0;
}

_Scan _scan(String path, String text) {
  final _Scan result = _Scan();
  final String ext = _extOf(path);
  final bool isPatch = ext == 'patch' || ext == 'diff';
  final bool isWorkflow = ext == 'yml' || ext == 'yaml';
  final List<String> lines = <String>[
    for (final String raw in text.split('\n'))
      // 补丁：去掉 diff 标记列；被删掉的行（`-`）不会被执行。
      if (!isPatch)
        raw.replaceAll('\r', '')
      else if (raw.startsWith('-'))
        ''
      else
        raw.isEmpty ? '' : raw.substring(1).replaceAll('\r', ''),
  ];
  final List<_Statement> statements = _statements(lines, path);

  for (int si = 0; si < statements.length; si++) {
    final _Statement s = statements[si];
    final List<({int offset, String what})> hits =
        <({int offset, String what})>[];
    for (final RegExpMatch m in _flagCandidate.allMatches(s.text)) {
      final String name = m[1]!;
      final String? full = _canonical(name);
      if (full == null) continue;
      if (full == _fullNames.first &&
          _decrementTail.matchAsPrefix(s.text, m.end) != null) {
        continue;
      }
      final _GitCommand? git = _governingGit(s.text, m.start);
      if (git == null) {
        // 缩写只在认得出是 git 的命令里才算（别的工具有自己的同前缀参数）。
        if (name != full) continue;
        if (_nonGitTools.containsKey(_commandWord(s.text, m.start))) continue;
      }
      hits.add((offset: m.start, what: '--$name'));
    }
    for (final RegExpMatch m in _shallowFile.allMatches(s.text)) {
      hits.add((offset: m.start, what: _shallowFileWhat));
    }

    for (final ({int offset, String what}) hit in hits) {
      result.occurrences++;
      final _GitCommand? git = _governingGit(s.text, hit.offset);
      // 1. 新建仓库。
      if (git != null && git.sub == 'clone') continue;
      final int at = s.lineOf(hit.offset);
      // 3. 受「已经是浅克隆」的判断管着。
      int scopeStart = 0;
      if (isWorkflow) {
        for (int j = at; j >= 0; j--) {
          if (_stepStart.hasMatch(lines[j])) {
            scopeStart = j;
            break;
          }
        }
      }
      if (_probeGoverns(lines, at, scopeStart)) continue;
      // 2. 目标是脚本自己建的仓库。
      final String? dir = git?.dashC;
      if (dir != null &&
          _ownedByScript(
            dir,
            statements.take(si),
            lines.sublist(0, s.firstLine),
          )) {
        continue;
      }
      final String why = git == null
          ? '认不出管着它的 git 命令，按「在当前仓库里取」处理'
          : dir == null
          ? '它动的是当前仓库（可能是开发者本机的完整克隆）'
          : '看不出 $dir 是脚本自己建的仓库';
      if (hit.what == _shallowFileWhat) result.shallowFileProblems++;
      result.problems.add(
        '$path:${at + 1}: ${lines[at].trim()}\n'
        '    ${hit.what}：$why，又不在「已经是浅克隆」的判断管着的分支里',
      );
    }
  }
  return result;
}

/// [text]（文件 [path] 的内容）里不合规的浅取，每处一句话。
List<String> shallowFetchProblems(String path, String text) =>
    _scan(path, text).problems;

// ---------------------------------------------------------------------------
// 触发面
// ---------------------------------------------------------------------------

/// 纯脚本类型：这些文件在仓库任何位置被改，PR / 直推都要跑本守卫所在的
/// ci-config-gate.yml（其余类型由 main.yml 的快门按路径字面量挑到本文件，
/// 以及合并后 develop 上的全量兜底）。
const List<String> _scriptGlobs = <String>[
  '**/*.sh',
  '**/*.bash',
  '**/*.ps1',
  '**/*.psm1',
  '**/*.bat',
  '**/*.cmd',
  '**/*.py',
  '**/*.mjs',
  '**/*.patch',
  '**/Dockerfile*',
];

void main() {
  // 测试语料里的参数同样拆开拼。
  final String depth = '--${_fullNames[0]}';
  final String deepen = '--${_fullNames[1]}';
  final String since = '--${_fullNames[2]}';
  final String exclude = '--${_fullNames[3]}';
  final String updateShallow = '--${_fullNames[4]}';
  const String probe = 'git rev-parse $_shallowProbe';

  group('判据 1：新建仓库', () {
    test('事故原样：当前仓库里无条件带 depth 的 fetch -> 红', () {
      final List<String> problems = shallowFetchProblems('x.sh', '''
set -euo pipefail
if [[ -z "\$base" ]]; then
  git fetch --no-tags $depth=1 origin develop
elif ! git cat-file -e "\$base^{commit}"; then
  git fetch --no-tags $depth=1 origin "\$base"
fi
''');
      expect(problems, hasLength(2));
      expect(problems.first, startsWith('x.sh:3: git fetch'));
      expect(problems.first, contains('当前仓库'));
    });

    test('clone 必须是 git 的子命令：注释 / 变量名 / 路径里的 clone 不算', () {
      // 复审反例一：事故原样写法加一句行尾注释。
      expect(
        shallowFetchProblems(
          'x.sh',
          'git fetch --no-tags $depth=1 origin "\$base"  # CI 的浅 clone 里只取这一个\n',
        ),
        hasLength(1),
      );
      // 复审反例二：-C 的目录变量叫 clone。
      expect(
        shallowFetchProblems(
          'x.sh',
          'git -C "\$clone" fetch $depth=1 origin x\n',
        ),
        hasLength(1),
      );
      expect(
        shallowFetchProblems('x.sh', '''
git --git-dir clone/.git fetch $depth=1 origin x
git -c alias.x=clone fetch $depth=1 origin x
git fetch $depth=1 "\$clone_url" clone
(cd "\$clone" && git fetch $depth=1)
echo clone; git fetch $depth=1
git clone a b && git fetch $depth=1
'''),
        hasLength(6),
      );
      // 参数表写法里别的参数叫 clone / 辅助函数的目录实参叫 clone。
      expect(
        shallowFetchProblems(
          'x.py',
          'subprocess.run(["git", "-C", clone, "fetch", "$depth", "1"])\n',
        ),
        hasLength(1),
      );
      expect(
        shallowFetchProblems(
          'x.dart',
          "git(clone, <String>['fetch', '$depth=1']);\n",
        ),
        hasLength(1),
      );
    });

    test('真的是 git clone（含全局选项、参数表、续行、多行参数表）-> 通过', () {
      expect(
        shallowFetchProblems('x.sh', '''
git clone $depth 1 https://example.invalid/a dir
git -c protocol.version=2 -C /tmp clone $since=2026-01-01 u d
[ ! -d libass ] && git clone $depth 1 --branch \$v u libass
git clone --quiet $depth 1 --branch "\${TAG}" \\
  https://example.invalid/a "\${WORK}/a"
git clone --quiet \\
  $depth 1 https://example.invalid/a "\${WORK}/b"
'''),
        isEmpty,
      );
      expect(
        shallowFetchProblems('x.ps1', '''
Invoke-Checked git @('clone', '$depth', '1', 'https://example.invalid/a', \$Src)
Invoke-Native 'clone' { git clone $depth 1 https://example.invalid/a \$flutter }
'''),
        isEmpty,
      );
      expect(
        shallowFetchProblems('x.json', '''
{
  "command": [
    "git",
    "clone",
    "$depth",
    "1",
    "https://example.invalid/a"
  ]
}
'''),
        isEmpty,
      );
      expect(
        shallowFetchProblems('x.dart', '''
run(sandbox, <String>[
  'git',
  'clone',
  if (shallow) '$depth=1',
  url,
]);
Process.runSync('git', <String>['clone', '$depth=1', url, dir.path]);
'''),
        isEmpty,
      );
    });

    test('续行 / 多行参数表里的 fetch 同样认得出 -> 红', () {
      expect(
        shallowFetchProblems('x.sh', '''
git fetch --no-tags \\
  $depth=1 origin develop
'''),
        hasLength(1),
      );
      expect(
        shallowFetchProblems('x.ps1', '''
git fetch --no-tags `
  $depth=1 origin develop
'''),
        hasLength(1),
      );
      expect(
        shallowFetchProblems('x.bat', '''
git fetch --no-tags ^
  $depth=1 origin develop
'''),
        hasLength(1),
      );
      expect(
        shallowFetchProblems('x.py', '''
subprocess.run([
    "git",
    "fetch",
    "$depth",
    "1",
])
'''),
        hasLength(1),
      );
      // 参数表里以 `*` 开头的一行是展开，不是注释。
      expect(
        shallowFetchProblems('x.py', '''
subprocess.run([
    "git", "fetch",
    *["$depth", "1"],
])
'''),
        hasLength(1),
      );
      // shell 的括号是子 shell：前一行的 clone 管不着后一行。
      expect(
        shallowFetchProblems('x.sh', '''
(
  git clone https://example.invalid/a b
  "\$GIT" fetch $depth=1
)
'''),
        hasLength(1),
      );
    });

    test('认不出是什么命令的一律按 fetch 处理', () {
      expect(
        shallowFetchProblems('x.sh', '''
DEPTH_ARG=$depth=1
args+=($depth "\$n")
"\$GIT" fetch $depth="\$n" origin x
git "\$cmd" $depth=1
'''),
        hasLength(4),
      );
      // folded YAML：命令与参数不在一行，也没有续行符。
      expect(
        shallowFetchProblems('x.yml', '''
      - run: >-
          git fetch origin
          $depth=1
'''),
        hasLength(1),
      );
    });

    test('其它浅取参数、唯一前缀缩写、pull、直接碰 shallow 文件同样算', () {
      String only(String line) =>
          shallowFetchProblems('x.sh', '$line\n').length.toString();
      expect(only('git fetch $since=2026-01-01 origin'), '1');
      expect(only('git fetch $exclude=v1 origin'), '1');
      expect(only('git pull $deepen=3 origin develop'), '1');
      expect(only('git fetch $updateShallow origin'), '1');
      expect(only('git submodule update --init $depth 1'), '1');
      // git 认唯一前缀。
      expect(only('git fetch ${depth.substring(0, 5)}=1 origin'), '1');
      expect(only('git fetch ${deepen.substring(0, 6)}=1 origin'), '1');
      expect(only('git fetch ${since.substring(0, 11)}=x origin'), '1');
      // 有歧义的前缀 git 自己就拒了，不算。
      expect(only('git fetch ${depth.substring(0, 4)}=1 origin'), '0');
      // 手写 shallow 文件。
      expect(only('echo "\$sha" > .git/${'shal'}low'), '1');
      expect(only('rm "\$(git rev-parse --git-path ${'shal'}low)"'), '1');
    });

    test('不是 git 的不算：别的工具的同名参数、代码里的自减', () {
      expect(
        shallowFetchProblems('x.sh', '''
ostree --repo="\$repo" pull --mirror $depth="\$PRUNE_DEPTH" live
  if ! sudo ostree pull $depth=5 live; then
codesign --force ${deepen.substring(0, 6)} --sign - "\$app"
'''),
        isEmpty,
      );
      // 命令词才算：语句里别处出现 ostree 不算。
      expect(
        shallowFetchProblems('x.sh', '"\$GIT" fetch $depth=1 # 不是 ostree\n'),
        hasLength(1),
      );
      expect(
        shallowFetchProblems(
          'x.js',
          "if (c === '}' && $depth === 0) return i;\n"
              '$depth;\n'
              'if (depth > 0u) $depth;\n'
              "if (src[i] == ')' && $depth == 0) break;\n",
        ),
        isEmpty,
      );
    });
  });

  group('判据 2：脚本自己建的仓库', () {
    test('-C 目标是前面 clone 出来的 / mktemp 后 init 的 -> 通过', () {
      expect(
        shallowFetchProblems('x.sh', '''
WORK="\$(mktemp -d)"
git -C "\$WORK" init -q
if git -C "\${WORK}" fetch -q $depth=1 origin update-manifest 2>/dev/null &&
  git -C "\$WORK" show FETCH_HEAD:f > out; then
  :
fi
'''),
        isEmpty,
      );
      expect(
        shallowFetchProblems('x.ps1', '''
Invoke-Checked git @('clone', '--branch', \$Tag, 'https://example.invalid/a', \$Src)
Invoke-Checked git @('-C', \$Src, 'submodule', 'update', '--init', '$depth', '1')
'''),
        isEmpty,
      );
      expect(
        shallowFetchProblems('x.patch', '''
@@ -1,2 +1,5 @@
 mkdir -p deps && cd deps
+if [ ! -d libplacebo ]; then
+    git clone https://example.invalid/libplacebo.git libplacebo
+    git -C libplacebo submodule update --init --recursive $depth 1
+fi
'''),
        isEmpty,
      );
    });

    test('别的目录、克隆的来源、没有临时目录出身的 init -> 红', () {
      final List<String> other = shallowFetchProblems('x.sh', '''
WORK="\$(mktemp -d)"
git -C "\$WORK" init -q
git -C "\$WORKTREE" fetch -q $depth=1 origin develop
''');
      expect(other, hasLength(1));
      expect(other.single, contains(r'看不出 $WORKTREE 是脚本自己建的仓库'));
      // 从开发者仓库克隆出去，不等于开发者仓库是脚本建的。
      expect(
        shallowFetchProblems('x.sh', '''
git clone "\$ROOT" /tmp/copy
git -C "\$ROOT" fetch $depth=1 origin develop
'''),
        hasLength(1),
      );
      // 对已有仓库 git init 是空操作。
      expect(
        shallowFetchProblems('x.sh', '''
ROOT="\$(git rev-parse --show-toplevel)"
git -C "\$ROOT" init -q
git -C "\$ROOT" fetch $depth=1 origin develop
'''),
        hasLength(1),
      );
      // 变量后来被改指别处。
      expect(
        shallowFetchProblems('x.sh', '''
WORK="\$(mktemp -d)"
WORK="\$ROOT"
git -C "\$WORK" init -q
git -C "\$WORK" fetch $depth=1 origin develop
'''),
        hasLength(1),
      );
      // 补丁里被删掉的行不算数。
      expect(
        shallowFetchProblems('x.patch', '''
-    git clone https://example.invalid/a libplacebo
+    git -C libplacebo fetch $depth 1
'''),
        hasLength(1),
      );
    });
  });

  group('判据 3：受「已经是浅克隆」的判断管着', () {
    test('在「探针 == true」的分支里 -> 通过（直接比 / 经变量 / elif / 函数里）', () {
      expect(
        shallowFetchProblems('x.sh', '''
if [[ "\$($probe)" == true ]]; then
  git fetch $depth=1 origin "\$1"
fi
'''),
        isEmpty,
      );
      expect(
        shallowFetchProblems('x.sh', '''
shallow_before="\$($probe)"
fetch_commit() {
  if [[ "\$shallow_before" == "true" ]]; then
    git fetch --quiet --no-tags $depth=1 origin "\$1" >&2
  else
    git fetch --quiet --no-tags origin "\$1" >&2
  fi
}
'''),
        isEmpty,
      );
      expect(
        shallowFetchProblems('x.sh', '''
s="\$($probe)"
if [[ -z "\$1" ]]; then
  :
elif [ "\${s}" = true ]; then
  if has_commit "\$1"; then :; fi
  git fetch $depth=1 origin "\$1"
fi
'''),
        isEmpty,
      );
    });

    test('探针只是在前面出现过、写在后面 / 注释里 -> 红', () {
      expect(
        shallowFetchProblems('x.sh', '''
echo "shallow: \$($probe)"
git fetch $depth=1 origin "\$1"
'''),
        hasLength(1),
      );
      expect(
        shallowFetchProblems('x.sh', '''
if [[ "\$($probe)" == true ]]; then
  echo shallow
fi
git fetch $depth=1 origin "\$1"
'''),
        hasLength(1),
      );
      expect(
        shallowFetchProblems('x.sh', '''
git fetch $depth=1 origin "\$1"
$probe
'''),
        hasLength(1),
      );
      expect(
        shallowFetchProblems('x.sh', '''
# if [[ "\$($probe)" == true ]]; then
git fetch $depth=1 origin "\$1"
'''),
        hasLength(1),
      );
    });

    test('else 分支、反着比、或上别的条件、变量另有赋值 -> 红', () {
      expect(
        shallowFetchProblems('x.sh', '''
if [[ "\$($probe)" == true ]]; then
  :
else
  git fetch $depth=1 origin "\$1"
fi
'''),
        hasLength(1),
      );
      expect(
        shallowFetchProblems('x.sh', '''
if [[ "\$($probe)" != true ]]; then
  git fetch $depth=1 origin "\$1"
fi
'''),
        hasLength(1),
      );
      expect(
        shallowFetchProblems('x.sh', '''
if [[ "\$($probe)" == false ]]; then
  git fetch $depth=1 origin "\$1"
fi
'''),
        hasLength(1),
      );
      expect(
        shallowFetchProblems('x.sh', '''
if [[ "\$($probe)" == true ]] || [[ -n "\$CI" ]]; then
  git fetch $depth=1 origin "\$1"
fi
'''),
        hasLength(1),
      );
      expect(
        shallowFetchProblems('x.sh', '''
s="\$($probe)"
s=true
if [[ "\$s" == true ]]; then
  git fetch $depth=1 origin "\$1"
fi
'''),
        hasLength(1),
      );
      // 别的变量恰好等于 true。
      expect(
        shallowFetchProblems('x.sh', '''
s="\$($probe)"
if [[ "\$CI" == true ]]; then
  git fetch $depth=1 origin "\$1"
fi
'''),
        hasLength(1),
      );
    });

    test('workflow：探针必须在同一个 step 里', () {
      expect(
        shallowFetchProblems('x.yml', '''
jobs:
  a:
    steps:
      - run: |
          if [[ "\$($probe)" == true ]]; then
            git fetch $depth=1 origin "\$BASE"
          fi
'''),
        isEmpty,
      );
      expect(
        shallowFetchProblems('x.yml', '''
jobs:
  a:
    steps:
      - run: |
          if [[ "\$($probe)" == true ]]; then
      - run: |
            git fetch $depth=1 origin "\$BASE"
'''),
        hasLength(1),
      );
    });
  });

  test('仓库里被追踪的文件不会把完整克隆变成浅克隆', () {
    final Directory root = _repoRoot();
    final List<String> tracked = _trackedFiles(root);

    for (final String key in _notExecuted.keys) {
      expect(
        tracked.any((String path) => _coveredBy(key, path)),
        isTrue,
        reason: '_notExecuted 的条目 $key 已经不对应任何被追踪文件，删掉它',
      );
    }

    final List<String> problems = <String>[];
    final Map<String, int> probeCounts = <String, int>{
      for (final String prefix in _surfaceProbes.keys) prefix: 0,
    };
    final Set<String> reviewedSeen = <String>{};
    int scanned = 0;
    int occurrences = 0;
    for (final String path in tracked) {
      if (_isNotExecuted(path)) continue;
      final File file = File('${root.path}/$path');
      // 被追踪但工作区里没有（稀疏检出 / 本地删了没提交）：没有东西可扫。
      if (!file.existsSync()) continue;
      final String? text = _readText(file);
      if (text == null) continue;
      scanned++;
      for (final String prefix in _surfaceProbes.keys) {
        if (path.startsWith(prefix)) {
          probeCounts[prefix] = probeCounts[prefix]! + 1;
        }
      }
      if (!_flagCandidate.hasMatch(text) && !_shallowFile.hasMatch(text)) {
        continue;
      }
      final _Scan scan = _scan(path, text);
      occurrences += scan.occurrences;
      final ({int count, String reason})? reviewed =
          _reviewedShallowFileUses[path];
      if (reviewed != null) reviewedSeen.add(path);
      if (reviewed != null &&
          scan.shallowFileProblems == reviewed.count &&
          scan.problems.length == reviewed.count) {
        continue;
      }
      problems.addAll(scan.problems);
      if (reviewed != null) {
        problems.add(
          '$path: _reviewedShallowFileUses 登记的是 ${reviewed.count} 处直接碰 '
          'shallow 文件，现在是 ${scan.shallowFileProblems} 处（另有 '
          '${scan.problems.length - scan.shallowFileProblems} 处别的浅取）——'
          '逐处重新过一遍再改登记',
        );
      }
    }
    expect(
      reviewedSeen,
      _reviewedShallowFileUses.keys.toSet(),
      reason: '_reviewedShallowFileUses 里有已经不存在 / 扫不到的文件，删掉那一条',
    );

    expectScanScale(scanned, what: '被追踪的文本文件', atLeast: 18000, measured: 23237);
    for (final MapEntry<String, int> e in _surfaceProbes.entries) {
      expect(
        probeCounts[e.key],
        greaterThanOrEqualTo(e.value),
        reason:
            '扫描面在 ${e.key} 下只有 ${probeCounts[e.key]} 个文件（应不少于 '
            '${e.value}）：枚举坏了，或者这个目录搬走了——搬走就把 _surfaceProbes '
            '改成新位置，不要删掉这一条了事',
      );
    }
    // 匹配器没瞎：扫描面里确实有浅取（各第三方源码的 clone、临时仓库的 fetch、
    // resolve_base.sh 里浅克隆分支的那一处）。
    expectScanScale(occurrences, what: '浅取参数', atLeast: 20, measured: 26);

    expect(
      problems,
      isEmpty,
      reason:
          '这些脚本会在一个可能是完整克隆的仓库里做浅取，把它的历史截断：\n'
          '${problems.join('\n')}\n\n'
          '在完整克隆里带 depth 的 fetch 会把仓库变成浅克隆；本机的 .git 是主 checkout '
          '与全部 worktree 共用的。改法：先 `git rev-parse $_shallowProbe`，只有'
          '本来就是浅克隆时才带 depth，否则不带 depth 地取（基线已在本地就不取）；'
          '参照 packages/fushi_lints/tool/resolve_base.sh。',
    );
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('脚本类文件在任何位置被改，ci-config-gate.yml 都会跑（PR 与直推两处）', () {
    final String yml = File(
      '${_repoRoot().path}/.github/workflows/ci-config-gate.yml',
    ).readAsStringSync();
    final int pr = yml.indexOf('  pull_request:');
    final int push = yml.indexOf('  push:');
    final int end = yml.indexOf('\npermissions:');
    expect(pr, greaterThan(0));
    expect(push, greaterThan(pr));
    expect(end, greaterThan(push));
    for (final String glob in _scriptGlobs) {
      expect(
        yml.substring(pr, push),
        contains("- '$glob'"),
        reason: 'pull_request.paths 缺 $glob',
      );
      expect(
        yml.substring(push, end),
        contains("- '$glob'"),
        reason: 'push.paths 缺 $glob',
      );
    }
  });
}
