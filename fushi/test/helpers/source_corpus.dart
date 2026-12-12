/// 全仓源码守卫的**共享扫描语料**：`fushi/lib`、`../packages/<包>/lib` 这类整棵源码树，进程内
/// 只列一次、每个文件只读一次，原文 / 掩注释文本 / 语法树都按需算一次后缓存。
///
/// ## 为什么要它
///
/// 「枚举整棵源码树 → 逐文件读入 → [maskComments] → 正则 / 语法树匹配」是上百条源码守卫的
/// 共同形状。各写各的时，每条用例在测试体里同步把整棵树重读、重掩一遍：同一个测试文件里几条
/// 用例就重复几遍，而且 `strings.g.dart`（约 31 MB）、`database.g.dart`（约 5.6 MB）这种生成
/// 文件也被一并读入、掩码、跑正则——它们占了整棵树约四分之一的字节，却不是手写代码。慢节点上
/// 这类用例贴着 30 秒默认超时跑，整轮 local_gate 因此变红重跑（2026-12-08 self-mac 上
/// `magpie_per_game_upscaling_test.dart` 连续两轮超时）。
///
/// ## 契约
///
/// - **列目录只在这里**：扫描整棵源码树（`fushi/lib`、`fushi/lib/src`、`packages/<包>/lib`）
///   的守卫一律经 [dartSourcesUnder] 取文件，不自己 `listSync`。多个根由调用方自己逐根取
///   （`[for (final String r in roots) ...dartSourcesUnder(r)]`）：扫描面判据按调用点实参求根，
///   在本文件里替调用方遍历一个根列表的形参会让没调用它的测试也多出一处追不到根的列目录。
///   `scan_scope_declaration_guard_test.dart` 的「整树扫描只经共享语料」用例按扫描面判据
///   （与选测同一份数据流求值）逐处核对，自己列的会红。
/// - **扫描面声明不变**：本文件不写任何源码根字面量，根由调用方传进来；扫描面判据把列目录
///   追到调用方写出的字面量上，声明照旧写在写出根的那个文件里（测试自己，或
///   `product_source_roots.dart`）。所以迁到这里不改变任何测试的选测触发面。
/// - **生成文件默认不进语料**（[isGeneratedDartSource]：`*.g.dart`、`*.freezed.dart`）。
///   生成文件是生成器的输出，守卫管的是手写代码；确实要管生成文件的守卫显式传
///   `generated: GeneratedSources.include`，并在调用处写明为什么。
/// - 只收 `.dart` 文件；路径一律 `/` 分隔、相对测试工作目录 `fushi/`、按路径排序（跨机器
///   / 跨次运行顺序确定）。
/// - 同一个文件被多个根覆盖（`lib` 与 `lib/src`）时共享同一个 [SourceFile] 实例，只读一次。
///
/// 只依赖 `dart:io` 与 [maskComments]（不 import flutter_test / analyzer），app 的守卫、
/// 纯 Dart 包（如 `packages/fushi_server/test`）的守卫都能用；语法树在
/// `source_corpus_ast.dart` 的扩展 `SourceFileAst.unit` 上（同样按文件缓存一次）。
library;

import 'dart:io';

import 'source_mask.dart';

/// 生成文件是否进语料。
enum GeneratedSources {
  /// 默认：生成文件不进语料（守卫管手写代码）。
  exclude,

  /// 生成文件也进语料：只给确实要管生成器输出的守卫用，调用处写明理由。
  include,
}

/// 生成文件判据（唯一一处）：按文件名后缀认 `build_runner` / slang 一类生成器的产物。
///
/// 只认后缀、不认文件头的 `GENERATED` 注释：本仓几份带「DO NOT EDIT」头的文件
/// （`channel_constants.dart`、`fushi_card_template_data.dart`、
/// `web_browser_extension_settings_manifest.dart`）是本仓脚本生成、按普通源码提交的契约文件，
/// 守卫（如平台通道清单）恰恰要扫它们。
bool isGeneratedDartSource(String path) =>
    path.endsWith('.g.dart') || path.endsWith('.freezed.dart');

/// 语料里的一个源码文件。原文、掩码文本、语法树都是第一次取时才算，之后缓存。
final class SourceFile {
  SourceFile._(this.path);

  /// 相对测试工作目录（`fushi/`）的路径，`/` 分隔，如 `lib/src/a.dart`、
  /// `../packages/fushi_core/lib/b.dart`。
  final String path;

  /// 该文件的 [File] 句柄（给仍要 `File` 的调用方，如取 `lengthSync`）。
  File get file => File(path);

  /// 是否生成文件（[isGeneratedDartSource]）。
  bool get isGenerated => isGeneratedDartSource(path);

  /// 原文（与 `File(path).readAsStringSync()` 逐字一致，不归一换行）。
  late final String text = File(path).readAsStringSync();

  /// [maskComments] 后的文本：注释换成等长空白，字符串原样保留。
  late final String masked = maskComments(text);

  /// [maskCommentsAndStrings] 后的文本：注释与字符串内容都换成等长空白。
  late final String maskedCode = maskCommentsAndStrings(text);

  /// [maskCommentsAndScriptLines] 后的文本：注释与三引号脚本语料里的整行注释换成等长空白。
  late final String maskedScriptLines = maskCommentsAndScriptLines(text);

  @override
  String toString() => path;
}

/// 进程内共享：路径 → 文件（多个根覆盖同一文件时共用一份读入结果）。
final Map<String, SourceFile> _files = <String, SourceFile>{};

/// 进程内共享：根 → 该根下全部 `.dart` 文件（含生成文件，按路径排序）。
final Map<String, List<SourceFile>> _listings = <String, List<SourceFile>>{};

String _slashes(String path) => path.replaceAll(r'\', '/');

/// [root]（相对 `fushi/`，如 `lib`、`../packages/fushi_engine/lib`）下递归的全部 `.dart`
/// 文件，按路径排序。生成文件默认不收（见 [GeneratedSources]）。
///
/// 根不存在直接抛 [StateError]：「扫不到」不能静默退化成「没违规」。
List<SourceFile> dartSourcesUnder(
  String root, {
  GeneratedSources generated = GeneratedSources.exclude,
}) {
  final String key = _slashes(root);
  final List<SourceFile> all = _listings.putIfAbsent(key, () {
    final Directory dir = Directory(root);
    if (!dir.existsSync()) {
      throw StateError(
        '源码根 $root 不存在（工作目录 ${Directory.current.path}）——'
        '扫描根改名或工作目录不是 fushi/，守卫会静默扫空',
      );
    }
    final List<SourceFile> files = <SourceFile>[
      for (final File f in dir.listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.dart'))
          _files.putIfAbsent(
            _slashes(f.path),
            () => SourceFile._(_slashes(f.path)),
          ),
    ]..sort((SourceFile a, SourceFile b) => a.path.compareTo(b.path));
    return List<SourceFile>.unmodifiable(files);
  });
  return generated == GeneratedSources.include
      ? all
      : <SourceFile>[
          for (final SourceFile f in all)
            if (!f.isGenerated) f,
        ];
}

/// 已经被某次 [dartSourcesUnder] 列进语料的 [path]（相对 `fushi/`）；没列过返回 null。
/// 给按路径持有原文的旧 helper 复用语料里的掩码缓存，不触发列目录。
SourceFile? listedSourceFile(String path) => _files[_slashes(path)];

/// 字面量闸门：[source] 里含 [literals] 中至少一个。调用方写成
/// `mentionsAny(src, L) ? pattern.allMatches(src) : const <RegExpMatch>[]`——正则调用留在调用点
/// （正则捕获账本按调用点数），这里只给闸门判据。
///
/// 为什么值得单独一层：正则引擎在每个起点都要试一遍，整仓一亿多码元跑一条正则就是几秒到几十秒
/// （带 `\w*` 前导、变长后顾的更慢），而 `contains` 是线性的逐码元比较，快一两个数量级；守卫要找
/// 的东西绝大多数文件根本不含。闸门只省「必然为空」的那部分，匹配结果与直接跑正则逐个相同。
///
/// [literals] 由调用方按 pattern 写明——它必须是匹配的**必要条件**（每条分支都至少含其中一个，
/// 大小写一致）；写成充分条件或漏掉某条分支的字面量，就会把真匹配挡在门外。写不出必要字面量的
/// pattern 不要套这一层。
bool mentionsAny(String source, Iterable<String> literals) =>
    literals.any(source.contains);
