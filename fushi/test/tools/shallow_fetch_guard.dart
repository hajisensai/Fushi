// tests-for-changes: **
// tests-for-changes: fushi/**
// 守卫：仓库里的脚本不得把一个完整克隆变成浅克隆。
//
// 背景（真实事故，2026-11-28）：packages/fushi_lints/tool/ci_gate.sh 为了在 CI 的
// 浅克隆里拿到基线提交，无条件执行带浅取参数的 fetch。同一个脚本在开发者本机也
// 跑，而在完整克隆里这样取会写 .git 下的浅边界文件、把历史在那个提交处截断。
// 本机的 .git 是主 checkout 与全部 worktree 共用的，于是所有并行会话的
// rev-list --count（发布序号）、merge-base、rebase --onto、blame 一起坏掉。
//
// 规则只有一句，按行、不看这一行是什么命令：
//
//   扫描面里任何一行出现浅取参数（见 [_flagToken]：depth / deepen / 各
//   shallow- 开头的参数 / unshallow / update-shallow，含 git 认的前缀缩写，带不带
//   `=值` 都算），或者直接碰 .git 下那个浅边界文件（见 [_touchesBoundaryFile]），
//   除共享实现 [sharedImplementation] 里恰好 1 行外，必须在 [reviewedLines] 里
//   逐行登记：文件 + 那一行的原文 + 次数 + 理由。多一行、少一行、改了原文都红。
//
// 「在已有仓库里按需补一个提交」全仓只有 [sharedImplementation] 一个实现
// （tool/git_fetch_commit.sh：自己先问仓库是不是浅克隆，完整克隆里绝不带浅取
// 参数），别处要这个能力就调它。
//
// 新增一行合法的浅取（克隆进新目录、脚本自建的仓库、别的工具的同名参数……）时
// 作者要做的事见 [howToResolve]：登记那一行，并把 [reviewedTotal] 改成新的合计。
// [reviewedTotal] 不是配额——它必须恰好等于登记的总次数，用处只是让登记的每一次
// 增减都在 diff 里多出一处显眼的数字，评审看的就是这两处。
//
// 「这个字样是不是参数」只做一个词法判断（下面写作 ‹参数›，指两个连字符加参数名）：
// depth / deepen 两族必须带取值，所以 ‹参数› 后面（可隔空白）紧跟
//   ==  !=  <  >  <=  >=  ;  )  ]  ?  &&  ||
// 的，是变量名恰好同名的前置自减表达式（`‹参数› == 0`、`‹参数›;`），不命中。
// 这只看字样后面的一两个字符，不看它前面是什么命令。逐条核对过的结论：
//   - `‹参数›=1`、`‹参数› = 1`（单个等号，两侧带不带空格）、`‹参数› "$n"`、
//     `‹参数› $n`、`‹参数›=$n;`、`‹参数› 1)`（子 shell 结尾）、行尾、续行符：命中；
//   - `‹参数›, 1`：**命中**（取偏严的一侧）。逗号后面可以跟取值——不带引号的列表
//     写法（YAML 的 `[fetch, ‹参数›, 1]`）就是真参数，所以 `f(‹参数›, x)` 这种
//     把自减当实参的写法也算数，改写或登记；
//   - 不带取值的参数（unshallow / update-shallow / shallow-submodules）后面跟什么
//     都命中：`git fetch ‹参数›;`、`$(git fetch ‹参数›)`、`‹参数› && …` 都是完整的
//     真命令。以 shallow 开头的整类同理，不享受自减的放行。
// 除此之外**没有**任何「这种写法不算」的豁免：
//   - git clone（建新目录）照样登记，理由写清楚克隆进哪个新目录；
//   - 别的工具的同名参数（ostree / codesign）照样登记；
//   - 整行注释不豁免：注释里要讲这件事就换个不带参数原文的说法，或者登记。
// 以前这里试过三轮「解析命令结构来放行」（-C 的目录是不是自建的、在不在
// is-shallow-repository 的分支里、管着这个参数的是不是 git clone），每一轮都被
// 普通写法绕过（单行 if/else、花括号、多行并句、CMake 的 COMMAND、命令字符串表
// ……），已整个删掉：守卫不判断「这个参数归哪条命令管」。
//
// 扫描面：`git ls-files` 列出的**全部**被追踪文件（不是目录白名单，也不是扩展名
// 白名单——新建一个目录、换一种脚本类型都自动在面里）。只排除 [_notExecuted] 里
// 写了理由的「不会被执行的散文」，二进制文件按内容（前 8 KiB 里有 NUL）跳过。
//
// 触发面与扫描面对齐（扫的是全仓，所以任何文件被改都得跑）：
//   - CI：.github/workflows/history-guard.yml 的 no-old-history job 直接跑本
//     文件（`dart fushi/test/tools/shallow_fetch_guard.dart`，只用 dart:*，不要 pub get），
//     那条 workflow 对每条 PR、每次推 develop / main 都跑，不带路径过滤；
//   - 本地预检与 main.yml 快门（tool/pre_push_check.dart）：测试文件
//     fushi/test/tools/shallow_fetch_guard_test.dart 声明触发 glob `**`。
//   两处都由那份测试钉住：workflow 多出路径过滤、或声明的 glob 盖不住扫描面里的
//   某个文件，就红。
//
// 挡不住的（靠评审）：
//   - 把参数名本身拆开拼（`--$x=1`、本文件为了不扫到自己就是这么写的）；
//   - depth / deepen 不带引号、不带取值地单独存起来，取值在别处另给：
//     `opts+=(‹参数›)` 下一句再 `opts+=(1)`、`a=‹参数›; b=1`、在参数与取值之间插
//     一个重定向（`‹参数› >log 1`）。直接写在命令上的参数必有取值，不会落进这里；
//   - 经 libgit2 / GitPython 之类的库而不是 git 命令行取（本仓目前没有）；
//   - 登记过的那一行原文不变，但它的含义被**别的行**改了：它引用的变量在别处被
//     改指开发者的仓库，或者它是多行命令里单独成行的一个参数、同一条命令别的行
//     从 clone 换成了 fetch。登记只钉这一行，所以新登记尽量让命令与参数在同一行；
//   - 分两行碰浅边界文件（先 cd 进 .git，下一行再写一个不带路径的裸文件名）。
// actions/checkout 的 fetch-depth 是另一个键（runner 上新建的克隆），不匹配；
// 子模块（mode 160000）的内容属于另外的仓库。
//
// 行为层面的守卫（真的起 git 仓库跑脚本、量跑完是否仍非浅）在
// packages/fushi_lints/test/resolve_base_test.dart。
//
// 纯 dart:io，不 import 任何 package：CI 上只装 Dart SDK 就能跑（所以它不是
// _test.dart，而是测试树里一个带 main 的普通文件）。单测（词法规则的
// 正反例、登记对账）在 fushi/test/tools/shallow_fetch_guard_test.dart。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

// ---------------------------------------------------------------------------
// 扫描面
// ---------------------------------------------------------------------------

/// 不进扫描面的被追踪文件：不会被任何东西执行的散文，按后缀（`*.` 开头）。
/// **不是**「第三方目录整个跳过」——收进来的第三方脚本照扫（它们的构建脚本同样
/// 在开发者的克隆里跑）。每条都要有理由，且必须还盖得住至少一个被追踪文件
/// （过期条目红）。单个文件不在这里开口子：那是 [reviewedLines] 的事。
const Map<String, String> _notExecuted = <String, String>{
  '*.md':
      'Markdown 文档：讲事故经过、教人别这么写时必然要提到这些参数；不被执行。'
      '例外见 [_executedProse]',
};

/// 是散文、但会被代理当指令照着执行的目录（子代理定义、技能、命令）：这里的
/// Markdown 照扫，不享受 `*.md` 的排除。
const List<String> _executedProse = <String>['.claude/'];

bool _coveredBy(String key, String path) =>
    path.toLowerCase().endsWith(key.substring(1));

bool isNotExecuted(String path) =>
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
    throw StateError('git ls-files 失败（${r.exitCode}）：${r.stderr}');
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
const String shallowProbe = '--is-${'shal'}low-repository';

// 本文件自己也在扫描面里，所以下面的针一律拆开拼。
const String boundaryName = '${'shal'}low';
const String depthName = '${'dep'}th';
const String deepenName = '${'dee'}pen';

/// [name] 从 [least] 个字符起的全部前缀（长的在前），拼成正则的或。
String _prefixes(String name, int least) => <String>[
  for (int i = name.length; i >= least; i--) name.substring(0, i),
].join('|');

/// 浅取参数：git 的选项解析认唯一前缀，而「唯一」取决于子命令（clone / submodule
/// update 里两个字母就够，fetch / pull 里要三个），所以从最短的可能前缀起全认。
/// 以 shal 开头的长选项整类都算（since / exclude / submodules）。后面不许再接
/// 字母、数字、`-`，所以 `=值`、空格取值、引号、行尾都匹配，别的更长的选项名
/// 不会被误认。
///
/// depth / deepen 两族必须带取值：后面紧跟 [_notAValue] 的是同名变量的前置自减，
/// 不是参数（文件头有逐条结论）。其余参数不带取值，后面跟什么都算。
final RegExp _flagToken = RegExp(
  '--(?:(?:${_prefixes(depthName, 2)}|${_prefixes(deepenName, 3)})'
  '(?![\\w-])(?!\\s*(?:$_notAValue))|'
  '(?:${'shal'}[a-z-]*|${_prefixes('un$boundaryName', 2)}|'
  '${_prefixes('update-$boundaryName', 8)})(?![\\w-]))',
);

/// 取值必填的参数后面不可能出现的东西：比较 / 逻辑运算符与结束符号
/// `==` `!=` `<` `>`（含 `<=` `>=`）`;` `)` `]` `?` `&&` `||`。单个 `=` 不在里面
/// （`=值`），逗号也不在里面（列表写法里逗号后面可以跟取值）。
const String _notAValue = r'==|!=|[<>;)\]?]|&&|\|\|';

/// 这一行提到了 git 目录。
final RegExp _gitDirContext = RegExp(
  r'\.git(?![\w-])|git-dir|git-path|git-common-dir|GIT_DIR|GIT_COMMON_DIR|'
  r'gitDir|git_dir',
);

/// 独立成词的那个文件名。
final RegExp _boundaryWord = RegExp('(?<![\\w-])$boundaryName(?![\\w-])');

/// 整个字符串字面量就是那个文件名，或者它是一个路径段（拼路径时它常常单独
/// 占一行，那一行里没有 git 目录的字样）。
final RegExp _boundaryLiteral = RegExp(
  '[\'"]$boundaryName[\'"]|[/\\\\]$boundaryName(?![\\w.-])',
);

/// [line] 直接碰 .git 下的浅边界文件（手写 / 手删它同样改变仓库的浅 / 深状态）。
bool _touchesBoundaryFile(String line) =>
    _boundaryLiteral.hasMatch(line) ||
    (_gitDirContext.hasMatch(line) && _boundaryWord.hasMatch(line));

const String boundaryFileWhat = '直接碰 .git 下的浅边界文件';

/// 一行算数的浅取。
class ShallowHit {
  ShallowHit(this.path, this.lineNumber, this.line, this.what);

  final String path;

  /// 1 起。
  final int lineNumber;

  /// 那一行的原文（去首尾空白）。
  final String line;
  final String what;

  @override
  String toString() => '$path:$lineNumber: $line\n    $what';
}

/// [text]（文件 [path] 的内容）里全部算数的行（还没对照共享实现与登记）。
/// 一行最多算一次，不管里面有几个参数。
List<ShallowHit> shallowHits(String path, String text) {
  final List<ShallowHit> hits = <ShallowHit>[];
  final List<String> lines = text.split('\n');
  for (int i = 0; i < lines.length; i++) {
    final String line = lines[i].trim();
    final RegExpMatch? flag = _flagToken.firstMatch(line);
    if (flag != null) {
      hits.add(ShallowHit(path, i + 1, line, '浅取参数 ${flag[0]}'));
    } else if (_touchesBoundaryFile(line)) {
      hits.add(ShallowHit(path, i + 1, line, boundaryFileWhat));
    }
  }
  return hits;
}

/// 登记的是哪一类（只是给人看的分类，不参与判定）。
enum ReviewedKind {
  /// `git clone`：建的是新目录。
  newDirectory,

  /// 浅取的目标是脚本自己刚建的仓库 / 自己的缓存目录，不是开发者的克隆。
  ownRepository,

  /// 直接读写浅边界文件，逐处核实过无害。
  boundaryFile,

  /// 不是 git 命令：别的工具的同名参数、代码里的自减表达式、讲它们的文字。
  notGit,

  /// 写的是 git 命令，但所在文件是不会被执行的说明文字。
  notExecuted,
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

/// 登记里的占位符：原文中参数的两个连字符之间、文件名中间各插一个，免得本文件
/// 自己被扫到；比对前整个去掉。原文里真有这个字符的行登记不了（会红）。
const String reviewedMark = '¦';

/// [path] 里同一类、同一个理由的若干行（原文带 [reviewedMark] -> 次数）。
List<Reviewed> reviewedIn(
  String path,
  ReviewedKind kind,
  String reason,
  Map<String, int> lines,
) => <Reviewed>[
  for (final MapEntry<String, int> e in lines.entries)
    Reviewed(
      path,
      e.key.replaceAll(reviewedMark, ''),
      kind,
      reason,
      count: e.value,
    ),
];

const String _codesign =
    'codesign 的同名参数（递归签名 / 校验嵌套的代码），这一行的命令是 codesign，与 git 无关';
const String _codesignText =
    '讲 codesign 同名参数的注释 / 断言文字 / 用来在 workflow 文本里查找的字符串，不是 git 命令';

/// 逐行核实过的全部例外。行原文是钉死的：改了那一行、多一处、少一处都红，重新过
/// 一遍再改登记。新增条目的目标必须是新建的目录 / 脚本自己建的仓库，或根本不是
/// git 命令，理由里写清楚是哪一种——评审看的是这条登记与 [reviewedTotal] 的 diff；
/// 「当前仓库里按需浅取」不许进这里，去调 [sharedImplementation]。
final List<Reviewed> reviewedLines = <Reviewed>[
  ...reviewedIn(
    'tool/ios_sign_archive.py',
    ReviewedKind.notGit,
    _codesign,
    <String, int>{
      r'call(["codesign", "--verify", "-¦-deep", "--strict", str(app)])': 1,
    },
  ),
  ...reviewedIn(
    '.github/actions/build-mihon-macos/action.yml',
    ReviewedKind.notGit,
    _codesign,
    <String, int>{
      r'codesign --force -¦-deep --sign - --timestamp=none "$app_dir"': 1,
      r'codesign --verify -¦-deep --strict --verbose=2 "$app_dir"': 1,
    },
  ),
  ...reviewedIn(
    '.github/workflows/_build-macos.yml',
    ReviewedKind.notGit,
    _codesign,
    <String, int>{
      r'codesign --force -¦-deep --sign - --timestamp=none "$app_dir"': 2,
      r'codesign --verify -¦-deep --strict --verbose=2 "$app_dir"': 3,
      r'codesign --verify -¦-deep --strict --verbose=2 "$APP"': 1,
    },
  ),
  ...reviewedIn(
    '.github/workflows/_build-macos.yml',
    ReviewedKind.notGit,
    _codesignText,
    <String, int>{
      r'# 并用 `codesign --force -¦-deep --sign -` 重签整个 app，签在前面的': 1,
      r'# 满足同一条要求，授权一次长期有效。只重签外层（不带 -¦-deep），内层 Mach-O': 1,
      r'# 保持各自默认要求，`--verify -¦-deep --strict` 照常通过。': 1,
      r'# 主屏小组件扩展：前面几轮 `-¦-deep` 重签把它的沙盒 / App Group entitlements 洗掉了，': 1,
    },
  ),
  ...reviewedIn(
    'fushi/test/build/macos_adhoc_designated_requirement_guard_test.dart',
    ReviewedKind.notGit,
    _codesignText,
    <String, int>{
      r"isNot(contains('-¦-deep --sign')),": 1,
      r"'带 -¦-deep 会把同一条 identifier 要求盖到内层 Mach-O 上，'": 1,
      r'''r'codesign --force -¦-deep --sign - --timestamp=none "$app_dir"',''':
          1,
      r"reason: '之后任何 -¦-deep --sign - 重签都会把钉好的指定要求冲回 cdhash。',": 1,
    },
  ),
  ...reviewedIn(
    'fushi/test/build/release_sequence_floor_guard_test.dart',
    ReviewedKind.boundaryFile,
    '一处只读：问 git 当前仓库的浅边界文件在哪（rev-parse 的 git-path），判断 HEAD 的提交数有没有被截断；一处写：写的是测试自己在系统临时目录里 git init 出来的仓库，用来造浅历史场景',
    <String, int>{r"'shal¦low',": 2},
  ),
  ...reviewedIn(
    'fushi/test/tools/sched_cloud_test.dart',
    ReviewedKind.ownRepository,
    r'fresh 是用例刚在自己的临时目录里 git init --bare 出来的 ${tmp.path}/fresh.git（gitAt 带 at: fresh），'
        '仿会话作业那种只有一个提交的仓库；从同一临时目录里的仓库取，用完整个删掉',
    <String, int>{r"'-¦-depth=1',": 1},
  ),
  ...reviewedIn(
    'fushi/test/tools/git_transfer_test.dart',
    ReviewedKind.newDirectory,
    '从本机假远端克隆进测试自己的临时目录（一处是其中挂的小盘）',
    <String, int>{r"'clone', '--quiet', '-¦-depth=1', remote.url, seed, //": 2},
  ),
  ...reviewedIn(
    'fushi/test/tools/git_transfer_test.dart',
    ReviewedKind.ownRepository,
    'seed 是 setUp 里克隆进临时目录的仓库',
    <String, int>{
      r"'fetch', '--quiet', '-¦-depth=1', 'origin', 'develop', //": 2,
    },
  ),
  ...reviewedIn(
    'fushi/test/tools/git_transfer_test.dart',
    ReviewedKind.boundaryFile,
    '在临时仓库里摆一个被杀的 git 留下的锁文件，不碰浅边界本身',
    <String, int>{
      r"File('$seed/.git/shal¦low.lock').writeAsStringSync('');": 1,
      r"final File lock = File('$seed/.git/shal¦low.lock')..createSync();": 1,
    },
  ),
  ...reviewedIn(
    'fushi/tool/git_transfer.dart',
    ReviewedKind.boundaryFile,
    '第一行只读：HEAD 在不在浅边界上，用来认它是取来的；第二行是锁文件名单里的名字，'
        '只删没有进程打开的旧 <名字>.lock，不写浅边界',
    <String, int>{
      r"final File shallow = File('$dir/shal¦low');": 1,
      r"'shal¦low',": 1,
    },
  ),
  ...reviewedIn(
    'fushi/tool/apple/macos_widgets_sign.sh',
    ReviewedKind.notGit,
    _codesignText,
    <String, int>{
      r'# 为什么需要：release-desktop.yml 的 macOS 链路会多次 `codesign --force -¦-deep --sign -`':
          1,
    },
  ),
  ...reviewedIn(
    'fushi/tool/dist_test/worker_shim.sh',
    ReviewedKind.newDirectory,
    r'do_update 的 git clone --bare 进 $repo（"$tmp/repo"）：$tmp 在 do_update 里只赋值一次、取自 '
        r'mktemp -d "$u/fetch.XXXXXX"（worker 账户的 ~/.fushi-worker/update 下新建），trap 退出即删；'
        '只取官方 develop 尖端的树与清单里几份 worker 文件，不碰任何已有仓库',
    <String, int>{
      r'safe_git clone --quiet --bare -¦-depth 1 --filter=blob:none --single-branch \':
          1,
    },
  ),
  ...reviewedIn(
    'fushi/tool/patched_pub.dart',
    ReviewedKind.ownRepository,
    'gitTree() 取补丁包上游提交：先 `git init --bare` 一个工具自建的临时仓库（OwnedTemp，'
        '<store>/.tmp/<包>-git-<pid>-<时间>），这一行的 fetch 带 --git-dir 指向它，只取那一个提交，'
        '用完整个目录删掉；不碰开发者的 .git',
    <String, int>{r"'-¦-depth',": 1},
  ),
  ...reviewedIn(
    'fushi/tool/sched/sched_worker_scripts.dart',
    ReviewedKind.newDirectory,
    r'schedFetchOfficialScripts：git clone --bare 进 repo（${tmp.path}/repo），tmp 是同一函数里 '
        'tempParent.createTempSync 新建、finally 删掉的目录；clone 与这个参数同在这一行（dart format off）；'
        '与 worker_shim.sh do_update 同一取法（只要官方 develop 尖端的几份 worker 文件）',
    <String, int>{
      r"'clone', '--quiet', '--bare', '-¦-depth', '1', '--filter=blob:none',":
          1,
    },
  ),
  ...reviewedIn(
    'native/fushi_anki_sync/build.ps1',
    ReviewedKind.newDirectory,
    r'build.sh 那一行的 PowerShell 版：克隆进 .anki-src（$Src，:27），只在它的 .git 不存在时',
    <String, int>{
      r"Invoke-Checked git @('clone', '-¦-depth', '1', '--branch', $AnkiTag, 'https://github.com/ankitects/anki', $Src)":
          1,
    },
  ),
  ...reviewedIn(
    'native/fushi_anki_sync/build.ps1',
    ReviewedKind.ownRepository,
    r'build.sh 那一行的 PowerShell 版：$Src 固定是 .anki-src（:27），紧跟在 Invoke-Checked 的 clone 后面（clone 失败会 throw）',
    <String, int>{
      r"Invoke-Checked git @('-C', $Src, 'submodule', 'update', '--init', '-¦-depth', '1', 'ftl/core-repo', 'ftl/qt-repo')":
          1,
    },
  ),
  ...reviewedIn(
    'fushi/tool/sched/sched_remote_cloud.dart',
    ReviewedKind.newDirectory,
    'Codex 只在新的云端任务中克隆到独立的 /tmp/fushi，克隆失败就停止，不操作本机仓库。',
    <String, int>{
      r"'git clone --quiet -¦-depth 1 --branch develop https://github.com/hajisensai/Fushi.git /tmp/fushi\n'":
          1,
    },
  ),
  ...reviewedIn(
    'fushi/tool/sched/sched_remote_cloud.dart',
    ReviewedKind.boundaryFile,
    r'在云端一次性机器上执行：先 cd 进调度器在那台机器 $HOME/fushi-dist/ 下自己建的检出（进不去就停），把刚收到的快照提交记成没有父提交的边界；开发者的克隆不会到这一步',
    <String, int>{
      r'grep -qx $commit .git/shal¦low 2> /dev/null || echo $commit >> .git/shal¦low':
          1,
    },
  ),
  ...reviewedIn(
    'fushi/tool/sched/sched_session_queue.dart',
    ReviewedKind.ownRepository,
    r'SessionQueue._answer：开发机取会话提交的作业。仓库是 CloudBox 在同一函数 createTempSync 新建的目录里 '
        r'git init --bare 出来的 ${tmp.path}/input.git（git() 不带 at 就只在它里面跑），用完整个目录删掉；'
        '不碰开发者的 .git',
    <String, int>{r"'-¦-depth=1',": 1},
  ),
  ...reviewedIn(
    'tool/cloud_units/setup.sh',
    ReviewedKind.newDirectory,
    r'云端一次性机器的环境脚本：$base 是环境专属缓存根目录，只在「$base/seed/.git 不存在」的分支里克隆进新目录 seed',
    <String, int>{r'git clone --quiet -¦-depth 1 "$repo" "$base/seed"': 1},
  ),
  ...reviewedIn(
    'native/fushi_anki_sync/build.sh',
    ReviewedKind.newDirectory,
    r'克隆进本 crate 下不入库的 .anki-src（$SRC，:22），只在「.anki-src/.git 不存在」的分支里',
    <String, int>{
      r'git clone -¦-depth 1 --branch "$ANKI_TAG" https://github.com/ankitects/anki "$SRC"':
          1,
    },
  ),
  ...reviewedIn(
    'native/fushi_anki_sync/build.sh',
    ReviewedKind.ownRepository,
    r'$SRC 固定是本 crate 下不入库的 .anki-src（:22）；只在「.anki-src/.git 不存在」的分支里、紧跟在把 Anki 克隆进 $SRC 的那一行后面（set -e，克隆失败到不了这里）',
    <String, int>{
      r'git -C "$SRC" submodule update --init -¦-depth 1 ftl/core-repo ftl/qt-repo':
          1,
    },
  ),
  ...reviewedIn(
    'native/fushidicts/fushidicts_external/glaze/.github/workflows/gcc-p2996-reflection.yml',
    ReviewedKind.newDirectory,
    r'第三方 glaze 自己的 CI（本仓不跑）：把测试框架克隆进 /tmp/ut',
    <String, int>{
      r'run: git clone -¦-depth 1 --branch v1.1.0 https://github.com/openalgz/ut /tmp/ut':
          1,
    },
  ),
  ...reviewedIn(
    'native/fushidicts/fushidicts_external/glaze/.github/workflows/p2996-reflection.yml',
    ReviewedKind.newDirectory,
    r'第三方 glaze 自己的 CI（本仓不跑）：把测试框架克隆进 /tmp/ut',
    <String, int>{
      r'git clone -¦-depth 1 --branch v1.1.0 https://github.com/openalgz/ut /tmp/ut &&':
          1,
    },
  ),
  ...reviewedIn(
    'native/fushidicts/fushidicts_external/zstd/.github/workflows/windows-artifacts.yml',
    ReviewedKind.newDirectory,
    r'第三方 zstd 自己的 CI（本仓不跑）：把 zlib / lz4 克隆进 runner 的工作目录',
    <String, int>{
      r'git clone -¦-depth 1 --branch v1.3.1 https://github.com/madler/zlib': 1,
      r'git clone -¦-depth 1 --branch v1.10.0 https://github.com/lz4/lz4': 1,
    },
  ),
  ...reviewedIn(
    'native/third_party_licenses/manifest.json',
    ReviewedKind.newDirectory,
    r'fushi_anki_sync 的 prepare 命令表：git clone 进 .anki-src，ifMissing 才跑',
    <String, int>{r'"-¦-depth",': 1},
  ),
  ...reviewedIn(
    'packages/fushi_lints/test/resolve_base_test.dart',
    ReviewedKind.newDirectory,
    r'测试辅助 clone()：git clone 进系统临时目录下的沙箱（:60 的参数表），用来造浅克隆场景',
    <String, int>{r"if (depth != null) '-¦-depth=$depth',": 1},
  ),
  ...reviewedIn(
    'packages/fushi_lints/test/resolve_base_test.dart',
    ReviewedKind.notGit,
    '沙箱里一个克隆目录的名字（clone() 的第一个实参），不是 .git 下的那个文件',
    <String, int>{r"final Directory repo = clone('shal¦low', depth: 1);": 2},
  ),
  ...reviewedIn(
    'script/build_and_run.sh',
    ReviewedKind.notGit,
    _codesign,
    <String, int>{
      r'codesign --force -¦-deep --sign - \': 1,
      r'codesign --verify -¦-deep --strict "$app"': 1,
    },
  ),
  ...reviewedIn(
    'third_party/m_extension_server/UPSTREAM',
    ReviewedKind.notExecuted,
    '第三方源码的来源说明（散文，不被执行）：记录当初怎么把上游那一个提交取下来的',
    <String, int>{
      r'(`git fetch -¦-depth=1 <mirror> ee55c65106bb18bf81a5ddc660d321b4e14ea2f9`), and':
          1,
    },
  ),
  ...reviewedIn(
    'tool/bluray/platforms/patches/android-build.patch',
    ReviewedKind.newDirectory,
    r'打给 mpv-android 的 download-deps.sh：「deps/libass 不存在」才克隆进这个新目录',
    <String, int>{
      r'[ ! -d libass ] && git clone -¦-depth 1 --branch $v_libass https://github.com/libass/libass.git libass':
          1,
    },
  ),
  ...reviewedIn(
    'tool/bluray/platforms/patches/android-build.patch',
    ReviewedKind.ownRepository,
    r'打给 mpv-android 的 download-deps.sh：只在「deps/libplacebo 不存在」的分支里、紧跟在把 libplacebo 克隆进这个目录之后，目录没建出来时 git -C 直接失败',
    <String, int>{
      r'+    git -C libplacebo submodule update --init --recursive -¦-depth 1':
          1,
    },
  ),
  ...reviewedIn(
    'tool/ffmpeg-unified/mobile/prepare_kit.sh',
    ReviewedKind.newDirectory,
    r'把 ffmpeg-kit 克隆进调用方给的 <kit-dir>（:19），随后 :22 核对 HEAD 等于钉的提交',
    <String, int>{
      r'git clone --quiet -¦-depth 1 --branch "${FFMPEG_KIT_NEXT_TAG}" "${FFMPEG_KIT_NEXT_REPO}" "${KIT}"':
          1,
    },
  ),
  ...reviewedIn(
    'tool/ffmpeg-unified/prepare_ffmpeg_src.sh',
    ReviewedKind.newDirectory,
    r'把 FFmpeg 克隆进调用方给的 <dest-dir>；:18-21 先拒绝已存在且非空的目录',
    <String, int>{
      r'git clone --quiet -¦-depth 1 --branch "${FFMPEG_TAG}" "${FFMPEG_REPO}" "${DEST}"':
          1,
    },
  ),
  ...reviewedIn(
    'tool/ffmpeg-unified/windows/build_ffmpeg_msys2.sh',
    ReviewedKind.newDirectory,
    r'git clone 进 ${WORK} 下的新子目录（目标写在下一行的续行里）',
    <String, int>{
      r'git clone --quiet -¦-depth 1 --branch "${NV_CODEC_HEADERS_TAG}" \': 1,
      r'git clone --quiet -¦-depth 1 --branch "${AMF_TAG}" --filter=blob:none --sparse \':
          1,
    },
  ),
  ...reviewedIn(
    'tool/flutter_engine/build_patched_android_engine.sh',
    ReviewedKind.newDirectory,
    r'只在 <--root>/depot_tools 还不存在时把 depot_tools 克隆进去；只在 <--root>/flutter 还没有 .git 时把 Flutter 克隆进去',
    <String, int>{
      r'git clone -¦-depth 1 https://chromium.googlesource.com/chromium/tools/depot_tools.git "$root/depot_tools"':
          1,
      r'git clone -¦-depth 1 --branch "$flutter_version" https://github.com/flutter/flutter.git "$flutter"':
          1,
    },
  ),
  ...reviewedIn(
    'tool/flutter_engine/build_patched_android_engine.sh',
    ReviewedKind.ownRepository,
    r'$flutter = <--root>/flutter，只赋值一次。这一行在「$flutter/.git 不存在才克隆」的 else 分支：取的是那里已经存在的引擎构建树（由本脚本上面那行浅克隆出来，本来就是浅克隆），把它挪到新的 Flutter tag。成立的前提是 --root 是引擎构建专用的工作目录，不是开发者的仓库',
    <String, int>{
      r'git -C "$flutter" fetch -¦-depth 1 origin tag "$flutter_version"': 1,
    },
  ),
  ...reviewedIn(
    'tool/flutter_engine/build_patched_engine.ps1',
    ReviewedKind.newDirectory,
    r'只在 <-Root>/flutter 还没有 .git 时（:132）把 Flutter 克隆进去',
    <String, int>{
      r'git clone -¦-depth 1 --branch $FlutterVersion https://github.com/flutter/flutter.git $flutter':
          1,
    },
  ),
  ...reviewedIn(
    'tool/flutter_engine/build_patched_engine.ps1',
    ReviewedKind.ownRepository,
    r'$flutter = <-Root>/flutter（:57）。这一行在 :132 的 else 分支：取的是那里已经存在的引擎构建树（由本脚本 :135 浅克隆出来，本来就是浅克隆），把它挪到新的 Flutter tag。成立的前提是 -Root 是引擎构建专用的工作目录，不是开发者的仓库',
    <String, int>{
      r"Invoke-Native 'fetch tag' { git -C $flutter fetch -¦-depth 1 origin tag $FlutterVersion }":
          1,
    },
  ),
  ...reviewedIn(
    'tool/libplacebo/build_placebo.sh',
    ReviewedKind.newDirectory,
    r'上一行先 rm -rf "$source_dir"，再克隆进这个脚本自己的源码子目录（目标在下一行的续行里）',
    <String, int>{r'git clone -¦-depth 1 --branch "$placebo_ref" \': 1},
  ),
  ...reviewedIn(
    'tool/linux/Dockerfile',
    ReviewedKind.newDirectory,
    r'镜像构建时把 Flutter 克隆进镜像里的 $FLUTTER_ROOT',
    <String, int>{
      r'&& git clone -¦-depth 1 --branch "$FLUTTER_VERSION" https://github.com/flutter/flutter.git "$FLUTTER_ROOT" \':
          1,
    },
  ),
  ...reviewedIn(
    'tool/linux/flatpak/flatpak_build.sh',
    ReviewedKind.notGit,
    r'ostree pull 的同名参数：OSTree 仓库的提交深度（$repo 是 flatpak 的 OSTree 仓库），与 git 仓库无关',
    <String, int>{
      r'ostree --repo="$repo" pull --mirror -¦-depth="$PRUNE_DEPTH" live': 1,
    },
  ),
  ...reviewedIn(
    'tool/publish_debug_pulse.sh',
    ReviewedKind.ownRepository,
    r'$WORK 只在 :54 赋值一次，取自 mktemp -d，:57 在里面 git init；取的是 update-manifest 分支的尖端，用完 trap 删掉',
    <String, int>{
      r'if git -C "$WORK" fetch -q -¦-depth=1 origin update-manifest 2>/dev/null &&':
          1,
    },
  ),
  ...reviewedIn(
    'tool/publish_debug_pulse.sh',
    ReviewedKind.ownRepository,
    r'同上一条的 $WORK（推送被拒后重取分支尖端）',
    <String, int>{
      r'if ! git -C "$WORK" fetch -q -¦-depth=1 origin update-manifest; then':
          1,
    },
  ),
  ...reviewedIn(
    'tool/publish_settings_catalog.sh',
    ReviewedKind.ownRepository,
    r'$WORK 只在 :57 赋值一次，取自 mktemp -d，:60 在里面 git init',
    <String, int>{
      r'if ! git -C "$WORK" fetch -q -¦-depth=1 origin update-manifest; then':
          1,
    },
  ),
];

/// [reviewedLines] 的总次数，必须**恰好相等**：加一条登记就加上它的次数，删一条
/// 就减掉。它不是配额，也不拦新增——用处是让登记的每一次增减在 diff 里多出一处
/// 显眼的数字（登记本身可能埋在几百行的表中间），评审据此看到「这条 PR 新开 /
/// 收掉了几处例外」。
const int reviewedTotal = 68;

/// 守卫红了之后作者该做什么。失败输出与文件头只有这一份说法。
const String howToResolve =
    '在完整克隆里带浅取参数的 fetch 会把仓库变成浅克隆；本机的 .git 是主 checkout 与'
    '全部 worktree 共用的。逐行处理：\n'
    '  1. 要的是「在已有仓库里按需补一个提交」：改成调 '
    '`bash $sharedImplementation <远端> <SHA>`（它自己判断仓库是不是浅克隆），不登记。\n'
    '  2. 确实无害（克隆进新目录、脚本自己建的仓库 / 缓存目录、别的工具的同名参数、'
    '讲它的注释与文字）：在 $guardSource 的 reviewedLines 里登记这一行'
    '（文件 + 去首尾空白的原文 + 次数 + 理由），并把同一个文件里的 reviewedTotal '
    '改成新的合计。两处改动都会出现在 PR 的 diff 里，评审看的就是它们；'
    '不需要另外申请。\n'
    '  3. 改写 / 删掉了一行登记过的：同步改 / 删那条登记，reviewedTotal 跟着改。\n'
    '守卫按行判、不看这一行是什么命令，注释也算。变量名恰好同名的前置自减'
    '（后面紧跟 == != < > ; ) ] ? && || 的）不命中，不用登记；后面跟逗号的算数。';

/// 本文件（仓库相对路径）。
const String guardSource = 'fushi/test/tools/shallow_fetch_guard.dart';

/// 本守卫的单测与触发声明所在的文件。
const String guardTest = 'fushi/test/tools/shallow_fetch_guard_test.dart';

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
    if (r.line != r.line.trim() || r.line.isEmpty) {
      problems.add('${r.path}: 登记「${r.line}」要写去掉首尾空白后的整行原文');
    }
    final String k = key(r.path, r.line);
    if (expected.containsKey(k)) {
      problems.add('${r.path}: 登记「${r.line}」重复，合成一条并写次数');
    }
    expected[k] = (expected[k] ?? 0) + r.count;
    if (!scannedPaths.contains(r.path)) {
      problems.add('${r.path}: 登记的文件已经不存在 / 不在扫描面，删掉这一条');
    }
  }
  final Map<String, int> seen = <String, int>{};
  final Map<String, List<ShallowHit>> byKey = <String, List<ShallowHit>>{};
  final List<ShallowHit> shared = <ShallowHit>[];
  for (final ShallowHit hit in hits) {
    if (hit.path == sharedImplementation) {
      shared.add(hit);
      continue;
    }
    final String k = key(hit.path, hit.line);
    seen[k] = (seen[k] ?? 0) + 1;
    (byKey[k] ??= <ShallowHit>[]).add(hit);
  }
  if (scannedPaths.contains(sharedImplementation) &&
      (shared.length != 1 || shared.single.what == boundaryFileWhat)) {
    problems.add(
      '$sharedImplementation: 共享实现里应当恰有一行带浅取参数（浅克隆分支里那一条，'
      '注释里也不许再写），现在是 ${shared.length} 行'
      '${shared.map((ShallowHit h) => '\n    $h').join()}',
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
      '${parts[0]}: 登记的那一行「${parts[1]}」已经不在了（改写过或删了，或者它根本'
      '不带浅取参数）——删掉这条登记；改写后的那一行按新写法重新过一遍',
    );
  }
  return problems;
}

// ---------------------------------------------------------------------------
// 全仓扫描
// ---------------------------------------------------------------------------

/// 扫描规模的下界（实测 2026-11-29：被追踪的文本文件 23271 个，算数的行 53 行）。
/// 只在量级塌掉时才响；因为枚举坏了而红的时候要修的是枚举，不是把数改小。
const int _minScannedFiles = 18000;
const int _minHits = 40;

/// 一次全仓扫描的结果。
class RepositoryScan {
  RepositoryScan({
    required this.scannedPaths,
    required this.hits,
    required this.failures,
  });

  /// 真的扫过的文件（被追踪、不在排除里、工作区里有、是文本）。
  final Set<String> scannedPaths;

  /// 全部算数的行（含共享实现里那一行与登记过的）。
  final List<ShallowHit> hits;

  /// 不合规的说明；空 = 通过。
  final List<String> failures;
}

/// 扫 [root]（仓库根）下全部被追踪文件，对照共享实现与 [reviewedLines]。
RepositoryScan scanRepository(Directory root) {
  final List<String> failures = <String>[];
  final List<String> tracked = _trackedFiles(root);

  for (final String key in _notExecuted.keys) {
    if (!key.startsWith('*.')) {
      failures.add('_notExecuted 只按后缀排除，「$key」不是 `*.后缀`');
    } else if (!tracked.any((String path) => _coveredBy(key, path))) {
      failures.add('_notExecuted 的条目 $key 已经不对应任何被追踪文件，删掉它');
    }
  }

  final Map<String, int> probeCounts = <String, int>{
    for (final String prefix in _surfaceProbes.keys) prefix: 0,
  };
  final Set<String> scannedPaths = <String>{};
  final List<ShallowHit> hits = <ShallowHit>[];
  for (final String path in tracked) {
    if (isNotExecuted(path)) continue;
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
    // 两种字样都没有的文件不可能有命中，不必逐行过。
    if (!text.contains(boundaryName) && !_flagToken.hasMatch(text)) continue;
    hits.addAll(shallowHits(path, text));
  }

  if (scannedPaths.length < _minScannedFiles) {
    failures.add(
      '只扫到 ${scannedPaths.length} 个被追踪的文本文件（应不少于 $_minScannedFiles）：'
      '枚举坏了（不在仓库根 / git ls-files 没列全），去修枚举，不要调低下界',
    );
  }
  for (final MapEntry<String, int> e in _surfaceProbes.entries) {
    if (probeCounts[e.key]! < e.value) {
      failures.add(
        '扫描面在 ${e.key} 下只有 ${probeCounts[e.key]} 个文件（应不少于 ${e.value}）：'
        '枚举坏了，或者这个目录搬走了——搬走就把 _surfaceProbes 改成新位置，'
        '不要删掉这一条了事',
      );
    }
  }
  // 匹配器没瞎：扫描面里确实有这些字样（登记过的那些 + 共享实现里的一行）。
  if (hits.length < _minHits) {
    failures.add('全仓只认出 ${hits.length} 行带浅取参数的（应不少于 $_minHits）：匹配器坏了');
  }
  for (final ShallowHit hit in hits) {
    if (hit.path == guardSource || hit.path == guardTest) {
      failures.add('守卫自己的文件里的针要拆开拼，不能扫到自己：\n    $hit');
    }
  }

  final File shared = File('${root.path}/$sharedImplementation');
  if (!shared.existsSync() ||
      !shared.readAsStringSync().contains(shallowProbe)) {
    failures.add('共享实现 $sharedImplementation 必须自己先问仓库是不是浅克隆');
  }

  final int registered = reviewedLines.fold<int>(
    0,
    (int sum, Reviewed r) => sum + r.count,
  );
  if (registered != reviewedTotal) {
    failures.add(
      'reviewedLines 登记合计 $registered 处，reviewedTotal 写的是 $reviewedTotal：'
      '两个数必须相等，加减登记时把 $guardSource 里的 reviewedTotal 改成 $registered',
    );
  }

  final List<String> problems = unreviewedProblems(
    hits,
    reviewedLines,
    scannedPaths: scannedPaths,
  );
  if (problems.isNotEmpty) {
    failures.add(
      '这些行带浅取参数（或直接碰 .git 下的浅边界文件）而没有逐行登记，或者登记与现状'
      '对不上：\n${problems.join('\n')}\n\n$howToResolve',
    );
  }
  return RepositoryScan(
    scannedPaths: scannedPaths,
    hits: hits,
    failures: failures,
  );
}

/// 从 [start] 向上找仓库根（含 docs/BUGS.md 与本文件的那一层）；找不到返回 null。
Directory? findRepositoryRoot(Directory start) {
  Directory dir = start.absolute;
  for (int i = 0; i < 8; i++) {
    if (File('${dir.path}/docs/BUGS.md').existsSync() &&
        File('${dir.path}/$guardSource').existsSync()) {
      return dir;
    }
    final Directory parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  return null;
}

/// `dart fushi/test/tools/shallow_fetch_guard.dart`（仓库内任何目录下都行）：扫全仓，
/// 不合规退出 1。.github/workflows/history-guard.yml 每条 PR / 每次推送都跑它。
void main() {
  final Directory? root = findRepositoryRoot(Directory.current);
  if (root == null) {
    stderr.writeln('shallow-fetch guard: 从 ${Directory.current.path} 向上找不到仓库根');
    exitCode = 2;
    return;
  }
  final RepositoryScan scan = scanRepository(root);
  stdout.writeln(
    'shallow-fetch guard: scanned ${scan.scannedPaths.length} tracked text '
    'files, ${scan.hits.length} line(s) carry a shallow-fetch flag, '
    '$reviewedTotal reviewed + 1 in $sharedImplementation',
  );
  if (scan.failures.isEmpty) {
    stdout.writeln('shallow-fetch guard: OK');
    return;
  }
  for (final String failure in scan.failures) {
    stderr.writeln('\n$failure');
  }
  // GitHub Actions 的标注：PR 页面顶上直接看得到。
  stdout.writeln(
    '::error title=Shallow-fetch guard::${scan.failures.length} problem(s); '
    'see the log of this step and $guardSource (howToResolve).',
  );
  exitCode = 1;
}
