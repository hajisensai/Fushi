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
//   除共享实现 [sharedImplementation] 里恰好 1 行外，必须在 [_reviewed] 里逐行
//   登记：文件 + 那一行的原文 + 次数 + 理由。多一行、少一行、改了原文都红；
//   登记的总次数有上限 [_reviewedCeiling]，只减不增。
//
// 「在已有仓库里按需补一个提交」全仓只有 [sharedImplementation] 一个实现
// （tool/git_fetch_commit.sh：自己先问仓库是不是浅克隆，完整克隆里绝不带浅取
// 参数），别处要这个能力就调它。
//
// 这里**没有**任何「这种写法不算」的语法豁免：
//   - git clone（建新目录）照样登记，理由写清楚克隆进哪个新目录；
//   - 别的工具的同名参数（ostree / codesign）、代码里变量名恰好相同的自减表达式
//     照样登记；
//   - 整行注释不豁免：注释里要讲这件事就换个不带参数原文的说法，或者登记。
// 以前这里试过三轮「解析命令结构来放行」（-C 的目录是不是自建的、在不在
// is-shallow-repository 的分支里、管着这个参数的是不是 git clone），每一轮都被
// 普通写法绕过（单行 if/else、花括号、多行并句、CMake 的 COMMAND、命令字符串表
// ……），已整个删掉：守卫不再判断「这个参数归哪条命令管」。
//
// 扫描面：`git ls-files` 列出的**全部**被追踪文件（不是目录白名单，也不是扩展名
// 白名单——新建一个目录、换一种脚本类型都自动在面里）。只排除 [_notExecuted] 里
// 写了理由的「不会被执行的散文」，二进制文件按内容（前 8 KiB 里有 NUL）跳过。
//
// 挡不住的（靠评审）：
//   - 把参数名本身拆开拼（`--$x=1`、本文件为了不扫到自己就是这么写的）；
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

/// 不进扫描面的被追踪文件：不会被任何东西执行的散文，按后缀（`*.` 开头）。
/// **不是**「第三方目录整个跳过」——收进来的第三方脚本照扫（它们的构建脚本同样
/// 在开发者的克隆里跑）。每条都要有理由，且必须还盖得住至少一个被追踪文件
/// （过期条目红）。单个文件不在这里开口子：那是 [_reviewed] 的事。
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
const String _probe = '--is-${'shal'}low-repository';

// 本文件自己也在扫描面里，所以下面的针一律拆开拼。
const String _boundaryName = '${'shal'}low';
const String _depthName = '${'dep'}th';
const String _deepenName = '${'dee'}pen';

/// [name] 从 [least] 个字符起的全部前缀（长的在前），拼成正则的或。
String _prefixes(String name, int least) => <String>[
  for (int i = name.length; i >= least; i--) name.substring(0, i),
].join('|');

/// 浅取参数：git 的选项解析认唯一前缀，而「唯一」取决于子命令（clone / submodule
/// update 里两个字母就够，fetch / pull 里要三个），所以从最短的可能前缀起全认。
/// 以 shal 开头的长选项整类都算（since / exclude / submodules）。后面不许再接
/// 字母、数字、`-`，所以 `=值`、空格取值、引号、行尾都匹配，别的更长的选项名
/// 不会被误认。
final RegExp _flagToken = RegExp(
  '--(?:${_prefixes(_depthName, 2)}|${_prefixes(_deepenName, 3)}|'
  '${'shal'}[a-z-]*|${_prefixes('un$_boundaryName', 2)}|'
  '${_prefixes('update-$_boundaryName', 8)})(?![\\w-])',
);

/// 这一行提到了 git 目录。
final RegExp _gitDirContext = RegExp(
  r'\.git(?![\w-])|git-dir|git-path|git-common-dir|GIT_DIR|GIT_COMMON_DIR|'
  r'gitDir|git_dir',
);

/// 独立成词的那个文件名。
final RegExp _boundaryWord = RegExp('(?<![\\w-])$_boundaryName(?![\\w-])');

/// 整个字符串字面量就是那个文件名，或者它是一个路径段（拼路径时它常常单独
/// 占一行，那一行里没有 git 目录的字样）。
final RegExp _boundaryLiteral = RegExp(
  '[\'"]$_boundaryName[\'"]|[/\\\\]$_boundaryName(?![\\w.-])',
);

/// [line] 直接碰 .git 下的浅边界文件（手写 / 手删它同样改变仓库的浅 / 深状态）。
bool _touchesBoundaryFile(String line) =>
    _boundaryLiteral.hasMatch(line) ||
    (_gitDirContext.hasMatch(line) && _boundaryWord.hasMatch(line));

const String _boundaryFileWhat = '直接碰 .git 下的浅边界文件';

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
      hits.add(ShallowHit(path, i + 1, line, _boundaryFileWhat));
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
List<Reviewed> _in(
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

const String _decrement = '前置自减表达式（变量名恰好与参数同名），不是命令行参数';
const String _codesign =
    'codesign 的同名参数（递归签名 / 校验嵌套的代码），这一行的命令是 codesign，与 git 无关';
const String _codesignText =
    '讲 codesign 同名参数的注释 / 断言文字 / 用来在 workflow 文本里查找的字符串，不是 git 命令';

/// 逐行核实过的全部例外。行原文是钉死的：改了那一行、多一处、少一处都红，重新过
/// 一遍再改登记。新增条目是评审事项（目标必须是新建的目录 / 脚本自己建的仓库，
/// 或根本不是 git 命令）；「当前仓库里按需浅取」不许进这里，去调
/// [sharedImplementation]。
final List<Reviewed> _reviewed = <Reviewed>[
  ..._in(
    '.github/workflows/build-multiplatform.yml',
    ReviewedKind.notGit,
    _codesign,
    <String, int>{
      r'codesign --force -¦-deep --sign - --timestamp=none "$app_dir"': 2,
      r'codesign --verify -¦-deep --strict --verbose=2 "$app_dir"': 2,
    },
  ),
  ..._in(
    '.github/workflows/release-desktop.yml',
    ReviewedKind.notGit,
    _codesign,
    <String, int>{
      r'codesign --force -¦-deep --sign - --timestamp=none "$app_dir"': 3,
      r'codesign --verify -¦-deep --strict --verbose=2 "$app_dir"': 4,
      r'codesign --verify -¦-deep --strict --verbose=2 "$APP"': 1,
    },
  ),
  ..._in(
    '.github/workflows/release-desktop.yml',
    ReviewedKind.notGit,
    _codesignText,
    <String, int>{
      r'# 并用 `codesign --force -¦-deep --sign -` 重签整个 app，签在前面的': 1,
      r'# 满足同一条要求，授权一次长期有效。只重签外层（不带 -¦-deep），内层 Mach-O': 1,
      r'# 保持各自默认要求，`--verify -¦-deep --strict` 照常通过。': 1,
      r'# 主屏小组件扩展：前面几轮 `-¦-deep` 重签把它的沙盒 / App Group entitlements 洗掉了，': 1,
    },
  ),
  ..._in(
    'fushi/lib/src/srs/srs_html_card_css.dart',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r"if (src[i] == ')' && -¦-depth == 0) break;": 1},
  ),
  ..._in(
    'fushi/test/android/download_keep_alive_wake_lock_guard_test.dart',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{
      r"if (src[i] == '}' && -¦-depth == 0) return src.substring(start, i + 1);":
          1,
    },
  ),
  ..._in(
    'fushi/test/android/open_with_uri_access_guard_test.dart',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{
      r"if (src[i] == '}' && -¦-depth == 0) return src.substring(start, i + 1);":
          1,
    },
  ),
  ..._in(
    'fushi/test/build/backup_srs_gen4_guard_test.dart',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r"if (src[i] == ')' && -¦-depth == 0) break;": 1},
  ),
  ..._in(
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
  ..._in(
    'fushi/test/build/release_sequence_floor_guard_test.dart',
    ReviewedKind.boundaryFile,
    '一处只读：问 git 当前仓库的浅边界文件在哪（rev-parse 的 git-path），判断 HEAD 的提交数有没有被截断；一处写：写的是测试自己在系统临时目录里 git init 出来的仓库，用来造浅历史场景',
    <String, int>{r"'shal¦low',": 2},
  ),
  ..._in(
    'fushi/test/build/windows_toast_ffi_boundary_guard_test.dart',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r"if (c == '}' && -¦-depth == 0) return i;": 1},
  ),
  ..._in(
    'fushi/test/media/audio_cd/audio_cd_import_test.dart',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r"if (c == ')' && -¦-depth == 0) {": 1},
  ),
  ..._in(
    'fushi/test/media/audiobook/audiobook_highlight_unawaited_error_test.dart',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r"if (ch == ')' && -¦-depth == 0) return i + 1;": 1},
  ),
  ..._in(
    'fushi/test/media/music/music_play_item_embedded_cover_bug5504_test.dart',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r"if (ch == ')' && -¦-depth == 0) break;": 1},
  ),
  ..._in(
    'fushi/test/media/video/video_subtitle_clock_wiring_guard_test.dart',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{
      r"if (ch == ')' && -¦-depth == 0) return src.substring(open, i);": 1,
    },
  ),
  ..._in(
    'fushi/test/models/sync_dict_refresh_reload_guard_test.dart',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{
      r"if (body[i] == '}' && -¦-depth == 0) return body.substring(open, i + 1);":
          1,
    },
  ),
  ..._in(
    'fushi/test/ops/ctl_ui_action_facade_coverage_guard_test.dart',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r"if (source[i] == '}' && -¦-depth == 0) {": 1},
  ),
  ..._in(
    'fushi/test/platform/home_widgets/apple_widget_contract_test.dart',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r"if (source[j] == '}' && -¦-depth == 0) break;": 1},
  ),
  ..._in(
    'fushi/test/reader/reader_popup_scroll_dismiss_wiring_test.dart',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r"if (source[i] == '}' && -¦-depth == 0) {": 1},
  ),
  ..._in(
    'fushi/test/srs/srs_remote_store_parity_guard_test.dart',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{
      r"if (src[i] == '}' && -¦-depth == 0) return src.substring(open, i + 1);":
          1,
    },
  ),
  ..._in(
    'fushi/test/third_party/media_kit_video_raster_never_waits_guard_test.dart',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r"if (source[i] == '}' && -¦-depth == 0) {": 1},
  ),
  ..._in(
    'fushi/test/third_party/media_kit_video_teardown_order_guard_test.dart',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r"if (source[i] == '}' && -¦-depth == 0) {": 1},
  ),
  ..._in(
    'fushi/tool/apple/macos_widgets_sign.sh',
    ReviewedKind.notGit,
    _codesignText,
    <String, int>{
      r'# 为什么需要：release-desktop.yml 的 macOS 链路会多次 `codesign --force -¦-deep --sign -`':
          1,
    },
  ),
  ..._in(
    'native/fushi_anki_sync/build.ps1',
    ReviewedKind.newDirectory,
    r'build.sh 那一行的 PowerShell 版：克隆进 .anki-src（$Src，:27），只在它的 .git 不存在时',
    <String, int>{
      r"Invoke-Checked git @('clone', '-¦-depth', '1', '--branch', $AnkiTag, 'https://github.com/ankitects/anki', $Src)":
          1,
    },
  ),
  ..._in(
    'native/fushi_anki_sync/build.ps1',
    ReviewedKind.ownRepository,
    r'build.sh 那一行的 PowerShell 版：$Src 固定是 .anki-src（:27），紧跟在 Invoke-Checked 的 clone 后面（clone 失败会 throw）',
    <String, int>{
      r"Invoke-Checked git @('-C', $Src, 'submodule', 'update', '--init', '-¦-depth', '1', 'ftl/core-repo', 'ftl/qt-repo')":
          1,
    },
  ),
  ..._in(
    'native/fushi_anki_sync/build.sh',
    ReviewedKind.newDirectory,
    r'克隆进本 crate 下不入库的 .anki-src（$SRC，:22），只在「.anki-src/.git 不存在」的分支里',
    <String, int>{
      r'git clone -¦-depth 1 --branch "$ANKI_TAG" https://github.com/ankitects/anki "$SRC"':
          1,
    },
  ),
  ..._in(
    'native/fushi_anki_sync/build.sh',
    ReviewedKind.ownRepository,
    r'$SRC 固定是本 crate 下不入库的 .anki-src（:22）；只在「.anki-src/.git 不存在」的分支里、紧跟在把 Anki 克隆进 $SRC 的那一行后面（set -e，克隆失败到不了这里）',
    <String, int>{
      r'git -C "$SRC" submodule update --init -¦-depth 1 ftl/core-repo ftl/qt-repo':
          1,
    },
  ),
  ..._in(
    'native/fushidicts/fushidicts_external/glaze/.github/workflows/gcc-p2996-reflection.yml',
    ReviewedKind.newDirectory,
    r'第三方 glaze 自己的 CI（本仓不跑）：把测试框架克隆进 /tmp/ut',
    <String, int>{
      r'run: git clone -¦-depth 1 --branch v1.1.0 https://github.com/openalgz/ut /tmp/ut':
          1,
    },
  ),
  ..._in(
    'native/fushidicts/fushidicts_external/glaze/.github/workflows/p2996-reflection.yml',
    ReviewedKind.newDirectory,
    r'第三方 glaze 自己的 CI（本仓不跑）：把测试框架克隆进 /tmp/ut',
    <String, int>{
      r'git clone -¦-depth 1 --branch v1.1.0 https://github.com/openalgz/ut /tmp/ut &&':
          1,
    },
  ),
  ..._in(
    'native/fushidicts/fushidicts_external/glaze/include/glaze/json/lazy.hpp',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r'-¦-depth;': 2},
  ),
  ..._in(
    'native/fushidicts/fushidicts_external/glaze/include/glaze/reflection/get_name.hpp',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r'-¦-depth;': 1},
  ),
  ..._in(
    'native/fushidicts/fushidicts_external/glaze/include/glaze/toml/skip.hpp',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r'-¦-depth;': 1},
  ),
  ..._in(
    'native/fushidicts/fushidicts_external/glaze/include/glaze/util/parse.hpp',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r'-¦-depth;': 6},
  ),
  ..._in(
    'native/fushidicts/fushidicts_external/glaze/include/glaze/yaml/read.hpp',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r'-¦-depth;': 1},
  ),
  ..._in(
    'native/fushidicts/fushidicts_external/glaze/include/glaze/yaml/skip.hpp',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r'-¦-depth;': 1},
  ),
  ..._in(
    'native/fushidicts/fushidicts_external/zstd/.github/workflows/windows-artifacts.yml',
    ReviewedKind.newDirectory,
    r'第三方 zstd 自己的 CI（本仓不跑）：把 zlib / lz4 克隆进 runner 的工作目录',
    <String, int>{
      r'git clone -¦-depth 1 --branch v1.3.1 https://github.com/madler/zlib': 1,
      r'git clone -¦-depth 1 --branch v1.10.0 https://github.com/lz4/lz4': 1,
    },
  ),
  ..._in(
    'native/fushidicts/tests/ffi_guard_coverage_test.cpp',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r'if (-¦-depth == 0) return i + 1;': 1},
  ),
  ..._in(
    'native/galgame_hook/hook/adapters/entisgls_core.h',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r'-¦-depth;': 1},
  ),
  ..._in(
    'native/galgame_hook/hook/adapters/unity_mono_lookup_core.h',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{r'if (depth > 0u) -¦-depth;': 1},
  ),
  ..._in(
    'native/third_party_licenses/manifest.json',
    ReviewedKind.newDirectory,
    r'fushi_anki_sync 的 prepare 命令表：git clone 进 .anki-src，ifMissing 才跑',
    <String, int>{r'"-¦-depth",': 1},
  ),
  ..._in(
    'packages/fushi_lints/test/resolve_base_test.dart',
    ReviewedKind.newDirectory,
    r'测试辅助 clone()：git clone 进系统临时目录下的沙箱（:60 的参数表），用来造浅克隆场景',
    <String, int>{r"if (depth != null) '-¦-depth=$depth',": 1},
  ),
  ..._in(
    'packages/fushi_lints/test/resolve_base_test.dart',
    ReviewedKind.notGit,
    '沙箱里一个克隆目录的名字（clone() 的第一个实参），不是 .git 下的那个文件',
    <String, int>{r"final Directory repo = clone('shal¦low', depth: 1);": 2},
  ),
  ..._in(
    'script/build_and_run.sh',
    ReviewedKind.notGit,
    _codesign,
    <String, int>{
      r'codesign --force -¦-deep --sign - \': 1,
      r'codesign --verify -¦-deep --strict "$app"': 1,
    },
  ),
  ..._in(
    'third_party/m_extension_server/UPSTREAM',
    ReviewedKind.notExecuted,
    '第三方源码的来源说明（散文，不被执行）：记录当初怎么把上游那一个提交取下来的',
    <String, int>{
      r'(`git fetch -¦-depth=1 <mirror> ee55c65106bb18bf81a5ddc660d321b4e14ea2f9`), and':
          1,
    },
  ),
  ..._in(
    'tool/bluray/platforms/patches/android-build.patch',
    ReviewedKind.newDirectory,
    r'打给 mpv-android 的 download-deps.sh：「deps/libass 不存在」才克隆进这个新目录',
    <String, int>{
      r'[ ! -d libass ] && git clone -¦-depth 1 --branch $v_libass https://github.com/libass/libass.git libass':
          1,
    },
  ),
  ..._in(
    'tool/bluray/platforms/patches/android-build.patch',
    ReviewedKind.ownRepository,
    r'打给 mpv-android 的 download-deps.sh：只在「deps/libplacebo 不存在」的分支里、紧跟在把 libplacebo 克隆进这个目录之后，目录没建出来时 git -C 直接失败',
    <String, int>{
      r'+    git -C libplacebo submodule update --init --recursive -¦-depth 1':
          1,
    },
  ),
  ..._in(
    'tool/ffmpeg-unified/mobile/prepare_kit.sh',
    ReviewedKind.newDirectory,
    r'把 ffmpeg-kit 克隆进调用方给的 <kit-dir>（:19），随后 :22 核对 HEAD 等于钉的提交',
    <String, int>{
      r'git clone --quiet -¦-depth 1 --branch "${FFMPEG_KIT_NEXT_TAG}" "${FFMPEG_KIT_NEXT_REPO}" "${KIT}"':
          1,
    },
  ),
  ..._in(
    'tool/ffmpeg-unified/prepare_ffmpeg_src.sh',
    ReviewedKind.newDirectory,
    r'把 FFmpeg 克隆进调用方给的 <dest-dir>；:18-21 先拒绝已存在且非空的目录',
    <String, int>{
      r'git clone --quiet -¦-depth 1 --branch "${FFMPEG_TAG}" "${FFMPEG_REPO}" "${DEST}"':
          1,
    },
  ),
  ..._in(
    'tool/ffmpeg-unified/windows/build_ffmpeg_msys2.sh',
    ReviewedKind.newDirectory,
    r'git clone 进 ${WORK} 下的新子目录（目标写在下一行的续行里）',
    <String, int>{
      r'git clone --quiet -¦-depth 1 --branch "${NV_CODEC_HEADERS_TAG}" \': 1,
      r'git clone --quiet -¦-depth 1 --branch "${AMF_TAG}" --filter=blob:none --sparse \':
          1,
    },
  ),
  ..._in(
    'tool/flutter_engine/build_patched_engine.ps1',
    ReviewedKind.newDirectory,
    r'只在 <-Root>/flutter 还没有 .git 时（:132）把 Flutter 克隆进去',
    <String, int>{
      r'git clone -¦-depth 1 --branch $FlutterVersion https://github.com/flutter/flutter.git $flutter':
          1,
    },
  ),
  ..._in(
    'tool/flutter_engine/build_patched_engine.ps1',
    ReviewedKind.ownRepository,
    r'$flutter = <-Root>/flutter（:57）。这一行在 :132 的 else 分支：取的是那里已经存在的引擎构建树（由本脚本 :135 浅克隆出来，本来就是浅克隆），把它挪到新的 Flutter tag。成立的前提是 -Root 是引擎构建专用的工作目录，不是开发者的仓库',
    <String, int>{
      r"Invoke-Native 'fetch tag' { git -C $flutter fetch -¦-depth 1 origin tag $FlutterVersion }":
          1,
    },
  ),
  ..._in(
    'tool/libplacebo/build_placebo.sh',
    ReviewedKind.newDirectory,
    r'上一行先 rm -rf "$source_dir"，再克隆进这个脚本自己的源码子目录（目标在下一行的续行里）',
    <String, int>{r'git clone -¦-depth 1 --branch "$placebo_ref" \': 1},
  ),
  ..._in(
    'tool/linux/Dockerfile',
    ReviewedKind.newDirectory,
    r'镜像构建时把 Flutter 克隆进镜像里的 $FLUTTER_ROOT',
    <String, int>{
      r'&& git clone -¦-depth 1 --branch "$FLUTTER_VERSION" https://github.com/flutter/flutter.git "$FLUTTER_ROOT" \':
          1,
    },
  ),
  ..._in(
    'tool/linux/flatpak/flatpak_build.sh',
    ReviewedKind.notGit,
    r'ostree pull 的同名参数：OSTree 仓库的提交深度（$repo 是 flatpak 的 OSTree 仓库），与 git 仓库无关',
    <String, int>{
      r'ostree --repo="$repo" pull --mirror -¦-depth="$PRUNE_DEPTH" live': 1,
    },
  ),
  ..._in(
    'tool/publish_debug_pulse.sh',
    ReviewedKind.ownRepository,
    r'$WORK 只在 :54 赋值一次，取自 mktemp -d，:57 在里面 git init；取的是 update-manifest 分支的尖端，用完 trap 删掉',
    <String, int>{
      r'if git -C "$WORK" fetch -q -¦-depth=1 origin update-manifest 2>/dev/null &&':
          1,
    },
  ),
  ..._in(
    'tool/publish_debug_pulse.sh',
    ReviewedKind.ownRepository,
    r'同上一条的 $WORK（推送被拒后重取分支尖端）',
    <String, int>{
      r'if ! git -C "$WORK" fetch -q -¦-depth=1 origin update-manifest; then':
          1,
    },
  ),
  ..._in(
    'tool/publish_settings_catalog.sh',
    ReviewedKind.ownRepository,
    r'$WORK 只在 :57 赋值一次，取自 mktemp -d，:60 在里面 git init',
    <String, int>{
      r'if ! git -C "$WORK" fetch -q -¦-depth=1 origin update-manifest; then':
          1,
    },
  ),
  ..._in(
    'tools/browser-extension/popup-glass.test.js',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{
      r"else if (css[i] === '}' && -¦-depth === 0) return css.slice(start, i + 1);":
          1,
    },
  ),
  ..._in(
    'tools/browser-extension/shift-hover.test.js',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{
      r"else if (src[i] === '}' && -¦-depth === 0) return src.slice(start, i + 1);":
          2,
    },
  ),
  ..._in(
    'tools/browser-extension/side-panel-failed-track-retry.test.js',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{
      r"else if (src[i] === '}' && -¦-depth === 0) return src.slice(start, i + 1);":
          1,
    },
  ),
  ..._in(
    'tools/browser-extension/side-panel-offset-input.test.js',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{
      r"else if (src[i] === '}' && -¦-depth === 0) return src.slice(start, i + 1);":
          1,
    },
  ),
  ..._in(
    'tools/browser-extension/side-panel-subs-results-layout.test.js',
    ReviewedKind.notGit,
    _decrement,
    <String, int>{
      r"else if (src[i] === '}' && -¦-depth === 0) return src.slice(start, i + 1);":
          1,
    },
  ),
];

/// [_reviewed] 的总次数上限：**只减不增**。迁走一条就调小；要调大 = 新开一个例外，
/// 是评审 / 拍板事项，不是为了让守卫过关可以顺手改的数。
const int _reviewedCeiling = 89;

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
      (shared.length != 1 || shared.single.what == _boundaryFileWhat)) {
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
  const String depth = '--$_depthName';
  const String deepen = '--$_deepenName';
  const String since = '--$_boundaryName-since';
  const String exclude = '--$_boundaryName-exclude';
  const String updateBoundary = '--update-$_boundaryName';
  const String unBoundary = '--${'un'}$_boundaryName';
  const String probe = 'git rev-parse $_probe';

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
        'git clone --$_boundaryName-submodules u d',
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
        'fetch-$_depthName: 1',
        '          fetch-$_depthName: 0',
        'git fetch --d 1',
        'tool ${depth}s 3',
        'tool $depth-first',
        'tool ${deepen}ing',
        'tool --${_deepenName.substring(0, 4)}est',
        'git push --delete origin x',
        'git checkout --detach',
        'tool --debug',
        'git config --unset x',
        'diff --unified=3',
        'git fetch --update-head-ok',
        'git fetch --upload-pack=x',
        'git clone --shared a b',
        'final int d = $_depthName - 1;',
        probe,
        'final bool $_boundaryName = isBoundary(repo);',
        '// $_boundaryName copy of the list',
        '# see .gitignore for the $_boundaryName ones',
      ]) {
        expect(only(line), 0, reason: line);
      }
    });

    test('不看这一行是什么命令：clone、别的工具、自减、注释、文档里的指令都算', () {
      for (final String line in <String>[
        'git clone $depth 1 https://example.invalid/a dir',
        'git -c protocol.version=2 -C /tmp clone $since=2026-01-01 u d',
        '[ ! -d libass ] && git clone $depth 1 --branch \$v u libass',
        "Process.runSync('git', <String>['clone', '$depth=1', url, dir.path]);",
        'ostree --repo="\$repo" pull --mirror $depth="\$PRUNE_DEPTH" live',
        'codesign --force ${deepen.substring(0, 6)} --sign - "\$app"',
        'codesign "\$GIT" fetch $depth=1',
        "if (c === '}' && $depth === 0) return i;",
        '$depth;',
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
        'echo "\$sha" > .git/$_boundaryName',
        'rm "\$(git rev-parse --git-path $_boundaryName)"',
        'rm "\$(git rev-parse --git-dir)/$_boundaryName"',
        "File(p.join(dir.path, '.git', '$_boundaryName'));",
        "'$_boundaryName',",
        '"$_boundaryName"',
        'cd .git && echo "\$sha" > $_boundaryName',
        'del %GIT_DIR%\\$_boundaryName',
        '# 写 .git 下的 $_boundaryName 文件',
        // 认不出是不是 .git 下的那个：一个恰好同名的目录 / 字面量也算，登记。
        "final Directory repo = clone('$_boundaryName', depth: 1);",
      ]) {
        expect(only(line), 1, reason: line);
      }
      expect(
        shallowHits('x.sh', 'rm .git/$_boundaryName\n').single.what,
        _boundaryFileWhat,
      );
    });
  });

  test('扫描面的排除只有 Markdown，且 .claude/ 下的 Markdown 不享受', () {
    expect(_isNotExecuted('docs/agent/build.md'), isTrue);
    expect(_isNotExecuted('README.MD'), isTrue);
    expect(_isNotExecuted('.claude/agents/scout.md'), isFalse);
    expect(_isNotExecuted('third_party/m_extension_server/UPSTREAM'), isFalse);
    expect(_isNotExecuted('tool/x.sh'), isFalse);
    expect(_isNotExecuted('notes.txt'), isFalse);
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
        '$depth;',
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
          _in(listed, ReviewedKind.newDirectory, '测试用', <String, int>{
            cloneLine.replaceFirst('--', '-$reviewedMark-'): 1,
            "'shal${reviewedMark}low',": 2,
          });
      expect(marked.first.line, cloneLine);
      expect(marked.first.line, isNot(contains(reviewedMark)));
      expect(marked.last.count, 2);
      expect(
        check(<String, String>{
          listed: "$cloneLine\n'$_boundaryName',\n  '$_boundaryName',\n",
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
          sharedImplementation: 'echo x > .git/$_boundaryName\n',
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

  test('仓库里被追踪的文件只在共享实现与逐行登记过的地方出现浅取参数', () {
    final Directory root = _repoRoot();
    final List<String> tracked = _trackedFiles(root);

    for (final String key in _notExecuted.keys) {
      expect(key, startsWith('*.'), reason: '_notExecuted 只按后缀排除');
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
      // 两种字样都没有的文件不可能有命中，不必逐行过。
      if (!text.contains(_boundaryName) && !_flagToken.hasMatch(text)) continue;
      hits.addAll(shallowHits(path, text));
    }

    expectScanScale(
      scannedPaths.length,
      what: '被追踪的文本文件',
      atLeast: 18000,
      measured: 23270,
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
    // 匹配器没瞎：扫描面里确实有这些字样（登记过的那些 + 共享实现里的一行）。
    expectScanScale(hits.length, what: '带浅取参数的行', atLeast: 70, measured: 90);
    expect(
      hits.where(
        (ShallowHit h) => h.path.endsWith('shallow_fetch_guard_test.dart'),
      ),
      isEmpty,
      reason: '本文件里的针要拆开拼，不能让守卫扫到自己',
    );

    final String shared = File(
      '${root.path}/$sharedImplementation',
    ).readAsStringSync();
    expect(shared, contains(_probe), reason: '共享实现必须自己先问仓库是不是浅克隆');

    expect(
      _reviewed.fold<int>(0, (int sum, Reviewed r) => sum + r.count),
      lessThanOrEqualTo(_reviewedCeiling),
      reason:
          '_reviewed 只减不增：新的「在已有仓库里浅取」去调 $sharedImplementation；'
          '确实是新建目录 / 脚本自建仓库 / 不是 git 命令的新例外要评审，评审过再调上限',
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
          '这些行带浅取参数（或直接碰 .git 下的浅边界文件）而没有逐行登记，或者登记与'
          '现状对不上：\n'
          '${problems.join('\n')}\n\n'
          '在完整克隆里带浅取参数的 fetch 会把仓库变成浅克隆；本机的 .git 是主 checkout '
          '与全部 worktree 共用的。要在已有仓库里按需补一个提交，调 '
          '`bash $sharedImplementation <远端> <SHA>`（它自己判断仓库是不是浅克隆）。'
          '确实无害的（克隆进新目录、别的工具的同名参数……）在本文件的 _reviewed 里'
          '逐行登记并写理由——守卫不看这一行是什么命令，注释也算。',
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
