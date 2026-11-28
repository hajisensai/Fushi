// 守卫：仓库里的脚本不得把一个完整克隆变成浅克隆。
//
// 背景（真实事故，2026-11-28）：packages/fushi_lints/tool/ci_gate.sh 为了在 CI 的
// 浅克隆里拿到基线提交，无条件执行带 depth 的 fetch。同一个脚本在开发者本机也
// 跑，而在完整克隆里带 depth 的 fetch 会写 .git 下的 shallow 文件、把历史在那个
// 提交处截断。本机的 .git 是主 checkout 与全部 worktree 共用的，于是所有并行会话的
// rev-list --count（发布序号）、merge-base、rebase --onto、blame 一起坏掉。
//
// 规则（结构性的，不从脚本文本推断 shell 语义）：
//
//   「在已有仓库里按需补一个提交」全仓只有一个实现 —— [sharedImplementation]
//   （tool/git_fetch_commit.sh：自己先问仓库是不是浅克隆，完整克隆里绝不带浅取
//   参数）。除它之外，被追踪文件里带浅取参数（depth / deepen / shallow-since /
//   shallow-exclude / update-shallow，含 git 认的唯一前缀缩写；unshallow 是把仓库
//   补全，不在内）的命令行、以及直接碰 .git 下 shallow 文件的地方，只能是：
//
//     a. `git clone`：建的是新目录，不是本规则管的命令。判定从严——管着这个参数
//        的必须是字面的 `git`，`clone` 必须是它的子命令（`git` 之后只隔着认识的、
//        不改变「在哪个仓库上操作 / 子命令是什么」的全局选项），认不出就不算；
//     b. 不是 git：命令词是 [_nonGitTools] 里写了理由的别的工具，或有括号参数表的
//        代码里的自减表达式；
//     c. [_reviewed] 里逐条登记的一行：文件、整行原文、次数、理由都钉死。只收
//        「目标是脚本自己刚建的仓库 / 缓存目录」「不是 git 命令的文字」这类，
//        逐条核实过才进；总数有上限 [_reviewedCeiling]，只减不增。
//
//   其余一律红。以前这里有两条「看上下文放行」的启发式（-C 的目录是前面 clone /
//   mktemp 出来的；位于 is-shallow-repository == true 的分支里），连续两轮被普通
//   写法绕过，已删：要「按需浅取」就调共享实现，目标确实是自建仓库就登记。
//
// 扫描面：`git ls-files` 列出的**全部**被追踪文件（不是目录白名单，也不是扩展名
// 白名单——新建一个目录、换一种脚本类型都自动在面里）。只排除 [_notExecuted] 里
// 逐条写了理由的「不会被执行的散文」，二进制文件按内容（前 8 KiB 里有 NUL）跳过。
// 整行注释按文件类型认（shell 的 `#`、C 系的 `//`、bat 的 `::`），别的类型里
// 长得像注释的行照扫。
//
// 认不出是什么命令的（没有字面的 `git`、子命令是变量、参数表拆成几条语句拼）
// 一律算数：宁可红，让人把它写成认得出的形状或者去调共享实现。
//
// 挡不住的（都是蓄意构造，靠评审）：把参数名本身拆开拼（`--$x=1`）；经 libgit2 /
// GitPython 之类的库而不是 git 命令行取（本仓目前没有这种用法）；登记过的那一行
// 原文不变、但它引用的变量在别处被改指开发者的仓库。actions/checkout 的
// fetch-depth 是 runner 上新建的克隆，不在本守卫范围；子模块（mode 160000）的
// 内容属于另外的仓库。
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
  '*.md':
      'Markdown 文档：讲事故经过、教人别这么写时必然要提到这些参数；不被执行。'
      '例外见 [_executedProse]',
  'third_party/m_extension_server/UPSTREAM':
      '第三方源码的来源说明（散文）：记录当初是怎么把上游那一个提交取下来的；不被执行',
};

/// 是散文、但会被代理当指令照着执行的目录（子代理定义、技能、命令）：这里的
/// Markdown 照扫，不享受 `*.md` 的排除。
const List<String> _executedProse = <String>['.claude/'];

bool _coveredBy(String key, String path) => key.startsWith('*.')
    ? path.toLowerCase().endsWith(key.substring(1))
    : path == key;

bool _isNotExecuted(String path) =>
    !_executedProse.any(path.startsWith) &&
    _notExecuted.keys.any((String key) => _coveredBy(key, path));

/// 扫描面必须盖得住的位置（前缀 -> 至少要有这么多个被追踪文件进了扫描面）。
/// 它们是会在开发者的克隆里跑脚本的地方；任何一处塌成零，说明枚举坏了。
const Map<String, int> _surfaceProbes = <String, int>{
  '.github/workflows/': 20,
  '.github/actions/': 10,
  '.claude/': 5,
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
// 规则
// ---------------------------------------------------------------------------

/// 「在已有仓库里按需补一个提交」的唯一实现。
const String sharedImplementation = 'tool/git_fetch_commit.sh';

/// 「已经是浅克隆」的判断；共享实现必须先问它。
const String _shallowProbe = '--is-shallow-${'repository'}';

/// 登记的是哪一类。
enum ReviewedKind {
  /// 浅取的目标是脚本自己刚建的仓库 / 自己的缓存目录，不是开发者的克隆。
  ownRepository,

  /// 直接读写 shallow 文件，逐处核实过无害。
  shallowFile,

  /// 不是 git 命令（讲别的工具同名参数的文字），机械上分不出来。
  notGit,
}

/// 一条登记：[path] 里原文恰为 [line]（去首尾空白）的那一行，出现 [count] 次。
class Reviewed {
  const Reviewed(
    this.path,
    this.line,
    this.kind,
    this.reason, {
    this.count = 1,
  });

  final String path;
  final String line;
  final ReviewedKind kind;
  final String reason;
  final int count;
}

/// 逐条核实过的例外。行原文是钉死的：改了那一行、多一处、少一处都红，重新过一遍
/// 再改登记。新增条目是评审事项（目标必须是脚本自己建的仓库 / 缓存目录，或根本
/// 不是 git 命令）；「当前仓库里按需浅取」不许进这里，去调 [sharedImplementation]。
final List<Reviewed> _reviewed = <Reviewed>[
  Reviewed(
    'tool/publish_debug_pulse.sh',
    'if git -C "\$WORK" fetch -q ${_flag(0)}=1 origin update-manifest 2>/dev/null &&',
    ReviewedKind.ownRepository,
    r'$WORK 只在 :54 赋值一次，取自 mktemp -d，:57 在里面 git init；'
        '取的是 update-manifest 分支的尖端，用完 trap 删掉',
  ),
  Reviewed(
    'tool/publish_debug_pulse.sh',
    'if ! git -C "\$WORK" fetch -q ${_flag(0)}=1 origin update-manifest; then',
    ReviewedKind.ownRepository,
    '同上一条的 \$WORK（推送被拒后重取分支尖端）',
  ),
  Reviewed(
    'tool/publish_settings_catalog.sh',
    'if ! git -C "\$WORK" fetch -q ${_flag(0)}=1 origin update-manifest; then',
    ReviewedKind.ownRepository,
    r'$WORK 只在 :57 赋值一次，取自 mktemp -d，:60 在里面 git init',
  ),
  Reviewed(
    'native/fushi_anki_sync/build.sh',
    'git -C "\$SRC" submodule update --init ${_flag(0)} 1 ftl/core-repo ftl/qt-repo',
    ReviewedKind.ownRepository,
    r'$SRC 固定是本 crate 下不入库的 .anki-src（:22）；这一行只在「.anki-src/.git '
        '不存在」的分支里、紧跟在把 Anki 浅克隆进 \$SRC 的那一行后面（set -e，克隆'
        '失败到不了这里）',
  ),
  Reviewed(
    'native/fushi_anki_sync/build.ps1',
    "Invoke-Checked git @('-C', \$Src, 'submodule', 'update', '--init', "
        "'${_flag(0)}', '1', 'ftl/core-repo', 'ftl/qt-repo')",
    ReviewedKind.ownRepository,
    r'build.sh 那一行的 PowerShell 版：$Src 固定是 .anki-src（:27），紧跟在 '
        'Invoke-Checked 的 clone 后面（clone 失败会 throw）',
  ),
  Reviewed(
    'tool/bluray/platforms/patches/android-build.patch',
    'git -C libplacebo submodule update --init --recursive ${_flag(0)} 1',
    ReviewedKind.ownRepository,
    '打给 mpv-android 的 download-deps.sh：只在「deps/libplacebo 不存在」的分支里、'
        '紧跟在把 libplacebo 克隆进这个目录之后，目录没建出来时 git -C 直接失败',
  ),
  Reviewed(
    'tool/flutter_engine/build_patched_engine.ps1',
    "Invoke-Native 'fetch tag' { git -C \$flutter fetch ${_flag(0)} 1 origin tag "
        '\$FlutterVersion }',
    ReviewedKind.ownRepository,
    r'$flutter = <-Root>/flutter（:57），是本脚本自己浅克隆出来的引擎构建树'
        '（同一段的 if 分支），本来就是浅克隆；-Root 是引擎构建专用的工作目录',
  ),
  const Reviewed(
    'fushi/test/build/release_sequence_floor_guard_test.dart',
    "'${'shal'}low',",
    ReviewedKind.shallowFile,
    '一处只读：读当前仓库的 shallow 边界，判断 HEAD 的提交数有没有被截断；'
        '一处写：写的是测试自己在系统临时目录里 git init 出来的仓库，用来造浅历史场景',
    count: 2,
  ),
  Reviewed(
    'fushi/test/build/macos_adhoc_designated_requirement_guard_test.dart',
    "isNot(contains('${_abbrev(1, 6)} --sign')),",
    ReviewedKind.notGit,
    'codesign 的同名参数：断言 workflow 文本里没有某种 codesign 写法，不是命令',
  ),
  Reviewed(
    'fushi/test/build/macos_adhoc_designated_requirement_guard_test.dart',
    "'带 ${_abbrev(1, 6)} 会把同一条 identifier 要求盖到内层 Mach-O 上，'",
    ReviewedKind.notGit,
    'codesign 的同名参数：断言失败时的说明文字',
  ),
  Reviewed(
    'fushi/test/build/macos_adhoc_designated_requirement_guard_test.dart',
    "r'codesign --force ${_abbrev(1, 6)} --sign - --timestamp=none \"\$app_dir\"',",
    ReviewedKind.notGit,
    'codesign 命令的原文，作为在 workflow 文本里查找的字符串，不是命令',
  ),
  Reviewed(
    'fushi/test/build/macos_adhoc_designated_requirement_guard_test.dart',
    "reason: '之后任何 ${_abbrev(1, 6)} --sign - 重签都会把钉好的指定要求冲回 cdhash。',",
    ReviewedKind.notGit,
    'codesign 的同名参数：断言失败时的说明文字',
  ),
];

/// [_reviewed] 的总次数上限：**只减不增**。迁走一条就调小；要调大 = 新开一个例外，
/// 是评审 / 拍板事项，不是为了让守卫过关可以顺手改的数。
const int _reviewedCeiling = 13;

/// 会改写「仓库浅不浅」的 git 参数全名。针拆开拼，免得本文件自己被扫到。
const List<String> _fullNames = <String>[
  '${'dep'}th',
  '${'dee'}pen',
  '${'shallow'}-since',
  '${'shallow'}-exclude',
  'update-${'shallow'}',
];

String _flag(int i) => '--${_fullNames[i]}';

String _abbrev(int i, int length) => _flag(i).substring(0, length);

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
/// （`--depth == 0`、`--depth;`）。只在有括号参数表的代码文件里认。
final RegExp _decrementTail = RegExp(r'\s*(?:[;)\]<>!]|==)');

/// 直接碰 .git 下的 shallow 文件（手写 / 手删它同样改变仓库的浅 / 深状态）：
/// 语句里有 git 目录的字样，又有一个叫 shallow 的路径段 / 字符串字面量。
final RegExp _gitDirContext = RegExp(
  r'\.git(?![\w-])|git-dir|git-path|git-common-dir|GIT_DIR|GIT_COMMON_DIR|'
  r'gitDir|git_dir',
);
final RegExp _shallowSegment = RegExp(
  '(?:[/\\\\\'"]|--git-path[\\s\'",=]+)${'shal'}low(?![\\w-])',
);

/// 整行注释的写法，按文件类型分。
enum _Comments {
  /// `#`：shell、YAML、Python、PowerShell、CMake、Dockerfile、没有扩展名的脚本。
  hash,

  /// `//`、块注释的续行（` * 文字` / ` */`）：C 系与 Dart / JS / Kotlin 等。
  slash,

  /// `::`、`rem`：bat / cmd。
  bat,

  /// 没有注释语法、或不认识的类型：每一行都算数。
  none,
}

const Set<String> _hashExts = <String>{
  'sh', 'bash', 'zsh', 'fish', 'yml', 'yaml', 'py', 'ps1', 'psm1', 'psd1', //
  'rb', 'pl', 'toml', 'cmake', 'mk', 'cfg', 'conf', 'ini', 'nix', //
  'properties', 'patch', 'diff', 'envrc', 'in', 'ac', 'am', 'awk', 'sed',
};

const Set<String> _slashExts = <String>{
  'dart', 'js', 'mjs', 'cjs', 'ts', 'tsx', 'jsx', 'java', 'kt', 'kts', //
  'swift', 'c', 'cc', 'cpp', 'cxx', 'h', 'hh', 'hpp', 'hxx', 'ipp', 'm', //
  'mm', 'rs', 'go', 'cs', 'gradle', 'groovy', 'proto', 'jsonc',
};

final RegExp _hashComment = RegExp(r'^\s*#');
final RegExp _slashComment = RegExp(r'^\s*(?://|/\*|\*(?:\s|/|$))');
final RegExp _batComment = RegExp(r'^\s*@?(?:::|rem\s)', caseSensitive: false);
final RegExp _never = RegExp(r'(?!)');

String _baseOf(String path) => path.substring(path.lastIndexOf('/') + 1);

String _extOf(String path) {
  final String base = _baseOf(path).toLowerCase();
  final int dot = base.lastIndexOf('.');
  return dot <= 0 ? '' : base.substring(dot + 1);
}

_Comments _commentsOf(String path) {
  final String ext = _extOf(path);
  final String base = _baseOf(path);
  if (ext == 'bat' || ext == 'cmd') return _Comments.bat;
  if (_slashExts.contains(ext)) return _Comments.slash;
  if (_hashExts.contains(ext)) return _Comments.hash;
  if (base == 'CMakeLists.txt' ||
      base == 'Podfile' ||
      base == 'Makefile' ||
      base.startsWith('Dockerfile') ||
      ext.isEmpty) {
    return _Comments.hash;
  }
  return _Comments.none;
}

RegExp _commentRegExp(String path) => switch (_commentsOf(path)) {
  _Comments.hash => _hashComment,
  _Comments.slash => _slashComment,
  _Comments.bat => _batComment,
  _Comments.none => _never,
};

/// 命令位置上的 `git`：前面不是路径 / 域名 / 变量的一部分，后面不是 `.git` 之类。
final RegExp _gitToken = RegExp(r'(?<![\w./\\$-])git(?:\.exe)?(?![\w.-])');

/// 命令分隔符：隔开之后前面那个 `git` 就管不着后面的参数了。命令替换 / 进程替换
/// 的开头（`$(`、反引号、`<(`、`>(`）也算：里面是另一条命令。
final RegExp _separator = RegExp(
  r';|&&|\|\||\||(?<![>&\d])&(?![&>\d])|\n|\$\(|`|[<>]\(',
);

/// 自己也有同名参数、但不是 git 的命令（命令词 -> 为什么不算）。只认命令词本身
/// （一条命令的第一个词），语句里别处出现这个词不算。
const Map<String, String> _nonGitTools = <String, String>{
  'ostree': 'ostree pull 的 depth 是 OSTree 仓库的提交深度，与 git 仓库无关',
  'codesign': 'codesign 的 deep 是递归签名嵌套的代码，与 git 无关',
};

/// 续行 / 多行参数表怎么并成一条语句。
enum _Family {
  /// shell 一类：只有行尾续行符才并（括号多半是子 shell，里面一行是一条命令）。
  shell,

  /// 有括号参数表的语言：未闭合的 `(` / `[` 也并。
  bracket,
}

const Set<String> _bracketExts = <String>{
  'dart', 'py', 'js', 'mjs', 'cjs', 'ts', 'tsx', 'jsx', 'json', 'jsonc', //
  'ps1', 'psm1', 'psd1', 'kts', 'gradle', 'groovy', 'rb', 'swift', 'kt', //
  'java', 'rs', 'go', 'cs', 'c', 'cc', 'cpp', 'cxx', 'h', 'hh', 'hpp', //
  'hxx', 'ipp', 'm', 'mm', 'cmake',
};

_Family _familyOf(String path) {
  final String base = _baseOf(path);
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
  final RegExp comment = _commentRegExp(path);
  final String ext = _extOf(path);
  final RegExp continuation = switch (ext) {
    'ps1' || 'psm1' || 'psd1' => RegExp(r'[`\\]\s*$'),
    'bat' || 'cmd' => RegExp(r'\^\s*$'),
    _ => RegExp(r'\\\s*$'),
  };
  final List<_Statement> out = <_Statement>[];
  int i = 0;
  while (i < lines.length) {
    if (comment.hasMatch(lines[i])) {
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
      if (j > i && comment.hasMatch(line)) line = '';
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

/// 不改变「在哪个仓库上操作 / 子命令是什么」的 git 全局选项：带一个独立取值的。
/// `-C <目录>` 只是换个目录再建新仓库；`-c <键=值>` 另查不是别名（见下）。
const Set<String> _harmlessGlobalWithValue = <String>{'-C', '-c'};

/// 同上，不带取值的。
const Set<String> _harmlessGlobalFlags = <String>{
  '--no-pager',
  '--paginate',
  '-p',
  '-P',
  '--no-replace-objects',
  '--no-optional-locks',
  '--no-lazy-fetch',
  '--no-advice',
  '--literal-pathspecs',
  '--glob-pathspecs',
  '--noglob-pathspecs',
  '--icase-pathspecs',
};

final RegExp _typeArgs = RegExp(r'<[\w?., ]+>(?=\s*\[)');
final RegExp _redirect = RegExp(r'^\d*[<>]');
final RegExp _wrapping = RegExp(r'''['"(),\[\]{}@]''');
final RegExp _subcommand = RegExp(r'^[a-z][a-z0-9-]*$');

/// 改变 git 操作对象的环境变量前缀（`GIT_DIR=… git clone …`）。
final RegExp _gitEnvPrefix = RegExp(r'\bGIT_\w+\s*=');

/// 去掉引号 / 括号 / 逗号。
String _clean(String token) => token.replaceAll(_wrapping, '');

/// 一条 git 命令：子命令（认不出为 null）与它在语句文本里的结束偏移。
class _GitCommand {
  _GitCommand(this.sub, this.end);

  final String? sub;
  final int end;
}

/// 解析 [text] 里从 [git]（[_gitToken] 的一次匹配）开始的那条命令。
///
/// 子命令从严：`git` 与子命令之间只许出现 [_harmlessGlobalWithValue] /
/// [_harmlessGlobalFlags]；别的选项（`--git-dir`、`--work-tree`、`--attr-source`、
/// 不认识的任何 `-x`）、`-c alias.*`、同一条命令前面的 `GIT_*=` 环境变量都让它
/// 「认不出」——认不出就不是 clone。
_GitCommand _parseGit(String text, RegExpMatch git) {
  int end = text.length;
  final Iterable<RegExpMatch> separators = _separator.allMatches(text, git.end);
  if (separators.isNotEmpty) end = separators.first.start;
  // `git(...)`：是一个叫 git 的辅助函数，实参怎么对应到命令行这里看不出来。
  if (git.end < text.length && text[git.end] == '(') {
    return _GitCommand(null, end);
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
  int segmentStart = 0;
  for (final RegExpMatch m in _separator.allMatches(text)) {
    if (m.end > git.start) break;
    segmentStart = m.end;
  }
  if (_gitEnvPrefix.hasMatch(text.substring(segmentStart, git.start))) {
    return _GitCommand(null, end);
  }
  final List<String> tokens = text
      .substring(git.end, end)
      .replaceAll(_typeArgs, '')
      .split(RegExp(r'[\s,]+'))
      .where((String t) => !_redirect.hasMatch(t))
      .map(_clean)
      .where((String t) => t.isNotEmpty)
      .toList();
  int i = 0;
  while (i < tokens.length) {
    final String t = tokens[i];
    if (_harmlessGlobalWithValue.contains(t)) {
      final String value = i + 1 < tokens.length ? tokens[i + 1] : '';
      if (t == '-c' && !RegExp(r'^[a-z][\w.-]*=').hasMatch(value)) {
        return _GitCommand(null, end);
      }
      if (t == '-c' && value.toLowerCase().startsWith('alias.')) {
        return _GitCommand(null, end);
      }
      i += 2;
    } else if (_harmlessGlobalFlags.contains(t)) {
      i++;
    } else if (t.startsWith('-')) {
      return _GitCommand(null, end);
    } else {
      return _GitCommand(_subcommand.hasMatch(t) ? t : null, end);
    }
  }
  return _GitCommand(null, end);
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

/// 一处算数的浅取：不是 clone、不是别的工具。
class ShallowHit {
  ShallowHit(this.path, this.lineNumber, this.line, this.what, this.why);

  final String path;

  /// 1 起。
  final int lineNumber;

  /// 那一行的原文（去首尾空白）。
  final String line;
  final String what;
  final String why;

  @override
  String toString() => '$path:$lineNumber: $line\n    $what：$why';
}

const String _shallowFileWhat = '直接碰 shallow 文件';

/// [text]（文件 [path] 的内容）里全部算数的浅取（还没对照共享实现与登记）。
List<ShallowHit> shallowHits(String path, String text) {
  final String ext = _extOf(path);
  final bool isPatch = ext == 'patch' || ext == 'diff';
  final bool bracket = _familyOf(path) == _Family.bracket;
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
  final List<ShallowHit> hits = <ShallowHit>[];
  for (final _Statement s in _statements(lines, path)) {
    void add(int offset, String what, String why) {
      final int at = s.lineOf(offset);
      hits.add(ShallowHit(path, at + 1, lines[at].trim(), what, why));
    }

    for (final RegExpMatch m in _flagCandidate.allMatches(s.text)) {
      final String name = m[1]!;
      final String? full = _canonical(name);
      if (full == null) continue;
      if (bracket &&
          name == _fullNames.first &&
          _decrementTail.matchAsPrefix(s.text, m.end) != null) {
        continue;
      }
      final _GitCommand? git = _governingGit(s.text, m.start);
      if (git == null) {
        if (_nonGitTools.containsKey(_commandWord(s.text, m.start))) continue;
        add(m.start, '--$name', '认不出管着它的命令，按「在已有仓库里浅取」处理');
      } else if (git.sub != 'clone') {
        add(
          m.start,
          '--$name',
          git.sub == null
              ? '认不出这条 git 命令的子命令，按「在已有仓库里浅取」处理'
              : 'git ${git.sub} 是在已有仓库里浅取',
        );
      }
    }
    if (_gitDirContext.hasMatch(s.text)) {
      for (final RegExpMatch m in _shallowSegment.allMatches(s.text)) {
        add(m.end - 1, _shallowFileWhat, '手写 / 手删它同样改变仓库的浅 / 深状态');
      }
    }
  }
  return hits;
}

/// 拿 [hits]（全仓的）对照共享实现与登记 [reviewed]，返回不合规的说明。
///
/// [scannedPaths]：这一轮真的扫过的文件，用来判登记是否过期。
List<String> unreviewedProblems(
  List<ShallowHit> hits,
  List<Reviewed> reviewed, {
  required Set<String> scannedPaths,
}) {
  final List<String> problems = <String>[];
  String key(String path, String line) => '$path\x00$line';
  final Map<String, int> expected = <String, int>{};
  for (final Reviewed r in reviewed) {
    if (r.path == sharedImplementation) {
      problems.add('登记里不该有共享实现 $sharedImplementation 自己');
    }
    if (r.reason.trim().isEmpty || r.count < 1) {
      problems.add('${r.path}: 登记「${r.line}」缺理由或次数不为正');
    }
    final String k = key(r.path, r.line);
    if (expected.containsKey(k)) {
      problems.add('${r.path}: 登记「${r.line}」重复，合成一条并写 count');
    }
    expected[k] = (expected[k] ?? 0) + r.count;
    if (!scannedPaths.contains(r.path)) {
      problems.add('${r.path}: 登记的文件已经不存在 / 不在扫描面，删掉这一条');
    }
  }
  final Map<String, int> seen = <String, int>{};
  final Map<String, List<ShallowHit>> byKey = <String, List<ShallowHit>>{};
  int shared = 0;
  for (final ShallowHit hit in hits) {
    if (hit.path == sharedImplementation) {
      shared++;
      if (hit.what == _shallowFileWhat) problems.add('$hit');
      continue;
    }
    final String k = key(hit.path, hit.line);
    seen[k] = (seen[k] ?? 0) + 1;
    (byKey[k] ??= <ShallowHit>[]).add(hit);
  }
  if (scannedPaths.contains(sharedImplementation) && shared != 1) {
    problems.add(
      '$sharedImplementation: 共享实现里应当恰有一处浅取（浅克隆分支里那一条），'
      '现在是 $shared 处',
    );
  }
  for (final MapEntry<String, int> e in seen.entries) {
    final int allowed = expected[e.key] ?? 0;
    if (e.value == allowed) continue;
    final List<ShallowHit> at = byKey[e.key]!;
    if (allowed == 0) {
      problems.addAll(at.map((ShallowHit h) => '$h'));
    } else {
      problems.add(
        '${at.first.path}: 「${at.first.line}」登记的是 $allowed 处，现在是 '
        '${e.value} 处（第 ${at.map((ShallowHit h) => h.lineNumber).join('、')} '
        '行）——逐处重新过一遍再改登记',
      );
    }
  }
  for (final MapEntry<String, int> e in expected.entries) {
    if (seen.containsKey(e.key)) continue;
    final List<String> parts = e.key.split('\x00');
    if (!scannedPaths.contains(parts[0])) continue;
    problems.add(
      '${parts[0]}: 登记的那一行「${parts[1]}」已经不在了（改写过或删了）——'
      '删掉这条登记；改写后的那一行按新写法重新过一遍',
    );
  }
  return problems;
}

/// 单个文件 [text] 在没有任何登记时的问题（单测用）。
List<String> shallowFetchProblems(String path, String text) => <String>[
  for (final ShallowHit hit in shallowHits(path, text)) '$hit',
];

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
  final String depth = _flag(0);
  final String deepen = _flag(1);
  final String since = _flag(2);
  final String exclude = _flag(3);
  final String updateShallow = _flag(4);
  const String probe = 'git rev-parse $_shallowProbe';
  const String shallowName = '${'shal'}low';

  int count(String path, String text) =>
      shallowFetchProblems(path, text).length;

  group('在已有仓库里浅取 -> 红', () {
    test('事故原样：当前仓库里无条件带 depth 的 fetch', () {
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
      expect(problems.first, contains('git fetch 是在已有仓库里浅取'));
    });

    test('其它浅取参数、唯一前缀缩写、pull、submodule update', () {
      int only(String line) => count('x.sh', '$line\n');
      expect(only('git fetch $since=2026-01-01 origin'), 1);
      expect(only('git fetch $exclude=v1 origin'), 1);
      expect(only('git pull $deepen=3 origin develop'), 1);
      expect(only('git fetch $updateShallow origin'), 1);
      expect(only('git submodule update --init $depth 1'), 1);
      // git 认唯一前缀。
      expect(only('git fetch ${_abbrev(0, 5)}=1 origin'), 1);
      expect(only('git fetch ${_abbrev(1, 6)}=1 origin'), 1);
      expect(only('git fetch ${_abbrev(2, 11)}=x origin'), 1);
      // 有歧义的前缀 git 自己就拒了，不算。
      expect(only('git fetch ${_abbrev(0, 4)}=1 origin'), 0);
      // unshallow 是把仓库补全，不在规则内。
      expect(only('git fetch --un$shallowName origin'), 0);
    });

    test('续行 / 多行参数表 / 折行 YAML 里的同样认得出', () {
      expect(count('x.sh', 'git fetch --no-tags \\\n  $depth=1 origin x\n'), 1);
      expect(count('x.ps1', 'git fetch --no-tags `\n  $depth=1 origin x\n'), 1);
      expect(count('x.bat', 'git fetch --no-tags ^\n  $depth=1 origin x\n'), 1);
      expect(
        count('x.py', '''
subprocess.run([
    "git",
    "fetch",
    "$depth",
    "1",
])
'''),
        1,
      );
      // 参数表里以 `*` 开头的一行是展开，不是注释。
      expect(
        count('x.py', '''
subprocess.run([
    "git", "fetch",
    *["$depth", "1"],
])
'''),
        1,
      );
      expect(
        count('x.yml', '''
      - run: >-
          git fetch origin
          $depth=1
'''),
        1,
      );
    });

    test('认不出是什么命令的一律算数（含缩写、变量承载的参数）', () {
      expect(
        count('x.sh', '''
DEPTH_ARG=$depth=1
args+=($depth "\$n")
"\$GIT" fetch $depth="\$n" origin x
"\$GIT" fetch ${_abbrev(0, 5)}=1 origin x
git "\$cmd" $depth=1
/usr/bin/git fetch $depth=1
echo $depth=1 | xargs git fetch
'''),
        7,
      );
      expect(
        count('x.dart', "git(clone, <String>['fetch', '$depth=1']);\n"),
        1,
      );
    });

    test('直接碰 shallow 文件（含拼路径的写法）', () {
      int only(String path, String line) => count(path, '$line\n');
      expect(only('x.sh', 'echo "\$sha" > .git/$shallowName'), 1);
      expect(only('x.sh', 'rm "\$(git rev-parse --git-path $shallowName)"'), 1);
      expect(only('x.sh', 'rm "\$(git rev-parse --git-dir)/$shallowName"'), 1);
      expect(
        only('x.dart', "File(p.join(dir.path, '.git', '$shallowName'));"),
        1,
      );
      // 只是一个叫这个名字的目录 / 变量，语句里没有 git 目录：不算。
      expect(
        only('x.dart', "final Directory repo = clone('$shallowName');"),
        0,
      );
      expect(only('x.dart', 'final bool $shallowName = isShallow(repo);'), 0);
    });
  });

  group('git clone：建的是新目录，不在规则内；判定从严', () {
    test('真的是 git clone（含全局选项、参数表、续行、多行参数表）-> 通过', () {
      expect(
        shallowFetchProblems('x.sh', '''
git clone $depth 1 https://example.invalid/a dir
git -c protocol.version=2 -C /tmp clone $since=2026-01-01 u d
git --no-pager clone $depth 1 u d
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
  '-c',
  'protocol.file.allow=always',
  'clone',
  if (shallow) '$depth=1',
  url,
]);
Process.runSync('git', <String>['clone', '$depth=1', url, dir.path]);
'''),
        isEmpty,
      );
      expect(
        shallowFetchProblems(
          'Dockerfile',
          'RUN apt-get update \\\n'
              ' && git clone $depth 1 --branch "\$V" https://example.invalid/f "\$R" \\\n'
              ' && true\n',
        ),
        isEmpty,
      );
    });

    test('clone 必须是 git 的子命令：注释 / 变量名 / 路径 / 实参里的 clone 不算', () {
      expect(
        count(
          'x.sh',
          'git fetch --no-tags $depth=1 origin "\$base"  # CI 的浅 clone 里只取这一个\n',
        ),
        1,
      );
      expect(count('x.sh', 'git -C "\$clone" fetch $depth=1 origin x\n'), 1);
      expect(
        count('x.sh', '''
git --git-dir clone/.git fetch $depth=1 origin x
git -c alias.x=clone fetch $depth=1 origin x
git fetch $depth=1 "\$clone_url" clone
(cd "\$clone" && git fetch $depth=1)
echo clone; git fetch $depth=1
git clone a b && git fetch $depth=1
'''),
        6,
      );
      expect(
        count(
          'x.py',
          'subprocess.run(["git", "-C", clone, "fetch", "$depth", "1"])\n',
        ),
        1,
      );
      // shell 的括号是子 shell：前一行的 clone 管不着后一行。
      expect(
        count('x.sh', '''
(
  git clone https://example.invalid/a b
  "\$GIT" fetch $depth=1
)
'''),
        1,
      );
    });

    test('git 与 clone 之间只许认识的全局选项：别名、换仓库的选项、环境变量 -> 红', () {
      expect(
        count('x.sh', '''
git --attr-source clone fetch $depth=1 origin x
git -c alias.clone=fetch clone $depth=1 origin x
git -c "\$cfg" clone $depth=1 origin x
git --git-dir="\$ROOT/.git" clone $depth=1 u d
git --work-tree "\$ROOT" clone $depth=1 u d
git --exec-path=/x clone $depth=1 u d
git --config-env=alias.clone=X clone $depth=1 u d
GIT_DIR="\$ROOT/.git" git clone $depth=1 u d
GIT_DIR="\$ROOT/.git" git -C "\$d" fetch $depth=1
"\$GIT" clone $depth=1 u d
'''),
        10,
      );
      // 命令替换 / 进程替换里是另一条命令，外层的 clone 管不着它。
      expect(
        count('x.sh', '''
git clone u "\$d" \$("\$GIT" fetch $depth=1)
git clone u "\$d" `"\$GIT" fetch $depth=1`
git clone u "\$d" <("\$GIT" fetch $depth=1)
'''),
        3,
      );
    });
  });

  group('以前「看上下文放行」的写法现在一律红（要么调共享实现，要么登记）', () {
    test('-C 指向「脚本自己建的」目录：clone 出来的、mktemp 后 init 的', () {
      expect(
        count('x.sh', '''
WORK="\$(mktemp -d)"
git -C "\$WORK" init -q
git -C "\${WORK}" fetch -q $depth=1 origin update-manifest
'''),
        1,
      );
      expect(
        count('x.ps1', '''
Invoke-Checked git @('clone', '--branch', \$Tag, 'https://example.invalid/a', \$Src)
Invoke-Checked git @('-C', \$Src, 'submodule', 'update', '--init', '$depth', '1')
'''),
        1,
      );
      // 补丁：加进去的行算，被删掉的行不算。
      expect(
        count('x.patch', '''
@@ -1,2 +1,5 @@
 mkdir -p deps && cd deps
-    git -C old fetch $depth 1
+    git clone https://example.invalid/libplacebo.git libplacebo
+    git -C libplacebo submodule update --init --recursive $depth 1
'''),
        1,
      );
    });

    test('复审反例：clone 的目标目录其实是开发者的仓库', () {
      // --reference 的值不是目标目录。
      expect(
        count('x.sh', '''
git clone "\$url" "\$dst" --reference "\$ROOT"
git -C "\$ROOT" fetch $depth=1 origin develop
'''),
        1,
      );
      // 单参数 clone：那个参数是来源。
      expect(
        count('x.sh', '''
git clone "\$ROOT"
git -C "\$ROOT" fetch $depth=1 origin develop
'''),
        1,
      );
      expect(
        count('x.sh', '''
git clone "\$url" -b "\$X"
git -C "\$X" fetch $depth=1 origin develop
'''),
        1,
      );
      // clone 之后变量被改指别处。
      expect(
        count('x.sh', '''
git clone "\$url" "\$d"
d="\$ROOT"
git -C "\$d" fetch $depth=1
'''),
        1,
      );
    });

    test('复审反例：「临时目录出身」的变量其实不是', () {
      for (final String assign in <String>[
        r'WORK="${1:-$(mktemp -d)}"',
        r'WORK="$ROOT" # not mktemp',
        r'cd x && WORK="$ROOT"',
      ]) {
        expect(
          count('x.sh', '''
$assign
git -C "\$WORK" init -q
git -C "\$WORK" fetch $depth=1 origin develop
'''),
          1,
          reason: assign,
        );
      }
    });

    test('复审反例：is-shallow-repository 的各种「判断」都不放行', () {
      for (final String body in <String>[
        // 正着比（以前放行的写法）。
        'if [[ "\$($probe)" == true ]]; then\n  git fetch $depth=1 origin x\nfi',
        'if [[ ! "\$($probe)" == true ]]; then\n  git fetch $depth=1 origin x\nfi',
        'if [[ "\$($probe)" == true ]]; then :; else\n  git fetch $depth=1 origin x\nfi',
        'if [[ "\$($probe)" == true ]]; then\n  :\nelse git fetch $depth=1 origin x\nfi',
        's="\$($probe)"\nif [ "\$s" = true -o -n "\$CI" ]; then\n  git fetch $depth=1\nfi',
        's="\$($probe)"\nif [[ -n "\$s" && "\$CI" == true ]]; then\n  git fetch $depth=1\nfi',
        'if [[ "\$($probe)" == trueish ]]; then\n  git fetch $depth=1 origin x\nfi',
        's="\$(git -C "\$tmp" rev-parse $_shallowProbe)"\n'
            'if [[ "\$s" == true ]]; then\n  git fetch $depth=1 origin x\nfi',
      ]) {
        expect(count('x.sh', '$body\n'), 1, reason: body);
      }
      expect(
        count('x.yml', '''
      - run: |
          if [[ "\$($probe)" == true ]]; then
            git fetch $depth=1 origin "\$BASE"
          fi
'''),
        1,
      );
    });

    test('复审反例：非 shell 文件里的 if 不闭合，管不到后面', () {
      expect(
        count('x.js', '''
if (sh('git rev-parse $_shallowProbe') === 'true') {
  log('shallow');
}
execSync('git fetch $depth=1 origin x');
'''),
        1,
      );
      expect(
        count('x.py', '''
if out(["git", "rev-parse", "$_shallowProbe"]) == "true":
    pass
subprocess.run(["git", "fetch", "$depth", "1"])
'''),
        1,
      );
    });
  });

  group('不是 git 的不算', () {
    test('别的工具的同名参数（只认命令词）', () {
      expect(
        shallowFetchProblems('x.sh', '''
ostree --repo="\$repo" pull --mirror $depth="\$PRUNE_DEPTH" live
  if ! sudo ostree pull $depth=5 live; then
codesign --force ${_abbrev(1, 6)} --sign - "\$app"
'''),
        isEmpty,
      );
      expect(
        count(
          'x.yml',
          '          codesign --verify ${_abbrev(1, 6)} --strict "\$a"\n',
        ),
        0,
      );
      // 命令词才算：语句里别处出现这个词不算。
      expect(count('x.sh', '"\$GIT" fetch $depth=1 # 不是 ostree\n'), 1);
      expect(count('x.sh', 'echo ostree; "\$GIT" fetch $depth=1\n'), 1);
      expect(count('x.sh', 'run ostree "\$GIT" fetch $depth=1\n'), 1);
      // 管着参数的是 git 就按 git 算，哪怕命令词是别的工具。
      expect(count('x.sh', 'codesign "\$(git fetch $depth=1)"\n'), 1);
    });

    test('代码里的自减：只在有括号参数表的代码文件里认', () {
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
      // shell 里没有自减：`--depth)` 是参数。
      expect(count('x.sh', 'x=\$(echo $depth); git fetch \$x=1\n'), 1);
    });
  });

  group('整行注释按文件类型认', () {
    test('本类型的注释不算', () {
      expect(count('x.sh', '# git fetch $depth=1\n'), 0);
      expect(count('x.yml', '      # 不带 $depth 地取\n'), 0);
      expect(count('x.dart', '// git fetch $depth=1\n'), 0);
      expect(count('x.dart', '/// 在完整克隆里 git fetch $depth=1 会截断历史\n'), 0);
      expect(count('x.c', ' * git fetch $depth=1\n'), 0);
      expect(
        count('x.bat', ':: git fetch $depth=1\nREM git fetch $depth=1\n'),
        0,
      );
    });

    test('别的类型里长得像注释的行照扫', () {
      expect(count('x.c', '#define CMD "git fetch $depth=1"\n'), 1);
      expect(count('x.sh', '// git fetch $depth=1\n'), 1);
      expect(count('x.sh', ' * git fetch $depth=1\n'), 1);
      expect(count('x.bat', '# & git fetch $depth=1\n'), 1);
      expect(count('x.xml', '<!-- --> git fetch $depth=1\n'), 1);
      // .claude 下的 Markdown 是代理照着执行的指令，没有注释语法。
      expect(count('.claude/agents/x.md', '# 先 git fetch $depth=1\n'), 1);
    });
  });

  group('对照共享实现与登记', () {
    const String listed = 'tool/own.sh';
    final String ownLine = 'git -C "\$WORK" fetch -q $depth=1 origin x';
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
    Reviewed entry({int count = 1, String? line}) => Reviewed(
      listed,
      line ?? ownLine,
      ReviewedKind.ownRepository,
      '测试用：目标是脚本自己建的仓库',
      count: count,
    );
    final String sharedBody =
        'if [[ "\$($probe)" == "true" ]]; then\n'
        '  git fetch --quiet $depth=1 "\$remote" "\$want"\n'
        'else\n'
        '  git fetch --quiet "\$remote" "\$want"\n'
        'fi\n';

    test('共享实现里那一处、登记过的那一行 -> 通过', () {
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

    test('共享实现以外的同一写法 -> 红；共享实现里多一处 / 没有 -> 红', () {
      expect(
        check(<String, String>{'tool/other.sh': sharedBody}),
        hasLength(1),
      );
      expect(
        check(<String, String>{
          sharedImplementation: '$sharedBody\ngit pull $deepen=1\n',
        }).single,
        contains('现在是 2 处'),
      );
      expect(
        check(<String, String>{
          sharedImplementation: 'git fetch origin x\n',
        }).single,
        contains('现在是 0 处'),
      );
    });

    test('登记只盖钉死的那一行那几次：改写、多一处、挪到别的文件都红', () {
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
          <String, String>{'tool/elsewhere.sh': '$ownLine\n', listed: ':\n'},
          reviewed: <Reviewed>[entry()],
        ),
        hasLength(2),
      );
    });

    test('过期 / 重复 / 没理由的登记 -> 红', () {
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
            Reviewed(listed, ownLine, ReviewedKind.ownRepository, ' '),
          ],
        ).single,
        contains('缺理由'),
      );
      expect(
        check(
          <String, String>{sharedImplementation: sharedBody},
          reviewed: <Reviewed>[
            Reviewed(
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

  test('仓库里被追踪的文件只在共享实现与登记过的地方浅取', () {
    final Directory root = _repoRoot();
    final List<String> tracked = _trackedFiles(root);

    for (final String key in _notExecuted.keys) {
      expect(
        tracked.any((String path) => _coveredBy(key, path)),
        isTrue,
        reason: '_notExecuted 的条目 $key 已经不对应任何被追踪文件，删掉它',
      );
    }

    final Map<String, int> probeCounts = <String, int>{
      for (final String prefix in _surfaceProbes.keys) prefix: 0,
    };
    final Set<String> scannedPaths = <String>{};
    final List<ShallowHit> hits = <ShallowHit>[];
    int candidates = 0;
    for (final String path in tracked) {
      if (_isNotExecuted(path)) continue;
      final File file = File('${root.path}/$path');
      // 被追踪但工作区里没有（稀疏检出 / 本地删了没提交）：没有东西可扫。
      if (!file.existsSync()) continue;
      final String? text = _readText(file);
      if (text == null) continue;
      scannedPaths.add(path);
      for (final String prefix in _surfaceProbes.keys) {
        if (path.startsWith(prefix)) {
          probeCounts[prefix] = probeCounts[prefix]! + 1;
        }
      }
      final int flags = _flagCandidate.allMatches(text).length;
      candidates += flags;
      // 两种字样都没有的文件不可能有命中，不必逐句拆。
      if (flags == 0 && !_shallowSegment.hasMatch(text)) continue;
      hits.addAll(shallowHits(path, text));
    }

    expectScanScale(
      scannedPaths.length,
      what: '被追踪的文本文件',
      atLeast: 18000,
      measured: 23269,
    );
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
    // 匹配器没瞎：扫描面里确实有这些参数的字样（各第三方源码的 clone、代码里的
    // 自减、别的工具的同名参数、共享实现与登记过的那几处）。
    expectScanScale(candidates, what: '浅取参数字样', atLeast: 70, measured: 90);

    final String shared = File(
      '${root.path}/$sharedImplementation',
    ).readAsStringSync();
    expect(shared, contains(_shallowProbe), reason: '共享实现必须自己先问仓库是不是浅克隆');

    expect(
      _reviewed.fold<int>(0, (int sum, Reviewed r) => sum + r.count),
      lessThanOrEqualTo(_reviewedCeiling),
      reason:
          '_reviewed 只减不增：新的「在已有仓库里浅取」去调 $sharedImplementation；'
          '确实是脚本自建仓库 / 不是 git 命令的新例外要评审，评审过再调上限',
    );

    final List<String> problems = unreviewedProblems(
      hits,
      _reviewed,
      scannedPaths: scannedPaths,
    );
    expect(
      problems,
      isEmpty,
      reason:
          '这些地方在一个可能是完整克隆的仓库里做浅取（或登记与现状对不上）：\n'
          '${problems.join('\n')}\n\n'
          '在完整克隆里带 depth 的 fetch 会把仓库变成浅克隆；本机的 .git 是主 checkout '
          '与全部 worktree 共用的。要在已有仓库里按需补一个提交，调 '
          '`bash $sharedImplementation <远端> <SHA>`（它自己判断仓库是不是浅克隆）；'
          '不要在别处自己写带浅取参数的 fetch / pull / submodule update。',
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
