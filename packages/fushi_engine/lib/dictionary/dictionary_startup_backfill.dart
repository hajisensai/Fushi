/// 存量词典的启动期补写（app 的词典维护服务与无头服务端启动共用这一处）。
///
/// 新导入的词典由导入端写好这些文件；这里只补「那一步出现之前导入的」词典。三步串行（都
/// 逐本读词典，并发只会互相抢 IO），每步都在后台维护 isolate 里逐本做，已是最新的原生侧
/// 只核对一个文件 / 头部就返回，第二次启动起基本零成本：
///
/// 1. `redirect_glossary.flag`（[FushiDicts.ensureRedirectFlags]）：装载只读这份标记、不扫描；
///    缺标记的旧词典在查词时只能逐条检测纯重定向 glossary。
/// 2. `styles.css` 第一行的「已内联样式表」标记（[FushiDicts.ensureInlinedStylesheetMarkers]）：
///    弹窗据此跳过释义里指向已内联样式表的 `<link>`，不再去媒体库取一个不存在的文件（404）。
/// 3. 翻阅键表 `headwords.index`（[FushiDicts.ensureHeadwordIndexes]，spec
///    `docs/specs/2026-12-10-mdx-browse-mode.md` §4.4）：只在 [kDictBrowseFeatureEnabled] 开着时跑。
///
/// 前两步的标记在下一次装载词典时生效、键表下一次翻阅调用就可用，本轮都不重载引擎。与删 /
/// 覆盖词典的串行化在原生门面里（借用账本 + 映射释放作用域内不开新扫描）；被推迟的等那次
/// 导入 / 删除结束后接着补（[runDeferredMaintenance]）。失败只交给宿主记日志：没补上的词典照旧可用（查词逐条检测、弹窗照旧去取样式表、
/// 翻阅显示「索引未就绪」）。
library;

import 'dart:io';

import 'package:fushi_dictionary/fushi_dictionary_core.dart';
import 'package:path/path.dart' as p;

/// 词典翻阅（MDX 翻阅 UI 与启动期后台补建 `headwords.index`）功能开关——app 与无头服务端
/// 共用这一个。
///
/// 2026-12-18 因后台建索引太慢关过（BUG-6244），建索引提速后重新打开（BUG-6378）。关闭时
/// app 隐藏所有 UI 入口与设置项，两个宿主都不在启动期补建键表，app 也不在查词后拉取翻阅桥
/// 候选。翻阅的两个只读操作（`dictionary.headwords.search` / `dictionary.article.get` 与服务端
/// 的 `server.` 同名操作）不受它影响：新导入的简单词典导入时就写好键表，照常可检索。
const bool kDictBrowseFeatureEnabled = true;

/// 补写的哪一步。
enum DictionaryBackfillStep {
  /// `redirect_glossary.flag`。
  redirectFlags,

  /// `styles.css` 的「已内联样式表」标记。
  inlinedStylesheets,

  /// 翻阅键表 `headwords.index`。
  headwordIndexes,
}

/// 一步的结果：[failed] 是补写失败、而且目录还在的词典名（途中被删掉的目录失败是正常的，
/// 不报）；这一步整个抛了异常时 [error] / [stack] 非空、[failed] 为空。
class DictionaryBackfillOutcome {
  const DictionaryBackfillOutcome(
    this.step, {
    this.failed = const <String>[],
    this.error,
    this.stack,
  });

  final DictionaryBackfillStep step;
  final List<String> failed;
  final Object? error;
  final StackTrace? stack;

  /// 宿主日志的一行（失败的词典名）；没有失败时 null。
  String? get failureMessage => failed.isEmpty
      ? null
      : switch (step) {
          DictionaryBackfillStep.redirectFlags =>
            'redirect_glossary.flag 补写失败（读不了）: ${failed.join(', ')}',
          DictionaryBackfillStep.inlinedStylesheets =>
            'styles.css 已内联样式表标记补写失败: ${failed.join(', ')}',
          DictionaryBackfillStep.headwordIndexes =>
            'headwords.index 补建失败: ${failed.join(', ')}',
        };
}

/// 按顺序跑补写（见库注释），每步完成就交给 [onStep]（宿主记日志、刷新依赖它的界面）。
///
/// [termDictionaryDirs]：释义词典的资源目录。[headwordIndexes] 默认跟随
/// [kDictBrowseFeatureEnabled]；测试可以显式打开。一步抛异常不挡后面的步骤。
Future<void> runDictionaryStartupBackfills(
  List<String> termDictionaryDirs, {
  required void Function(DictionaryBackfillOutcome outcome) onStep,
  bool headwordIndexes = kDictBrowseFeatureEnabled,
}) async {
  if (termDictionaryDirs.isEmpty) return;
  Future<void> run(
    DictionaryBackfillStep step,
    Future<List<String>> Function() failedDirs,
  ) async {
    try {
      final List<String> failed = <String>[
        for (final String dir in await failedDirs())
          if (await Directory(dir).exists()) p.basename(dir),
      ];
      onStep(DictionaryBackfillOutcome(step, failed: failed));
    } on Exception catch (e, stack) {
      onStep(DictionaryBackfillOutcome(step, error: e, stack: stack));
    }
  }

  await run(
    DictionaryBackfillStep.redirectFlags,
    () => runDeferredMaintenance(termDictionaryDirs, (List<String> dirs) async {
      final FushiRedirectFlagReport r = await FushiDicts.ensureRedirectFlags(
        dirs,
      );
      return (failed: r.unreadable, deferred: r.deferred);
    }),
  );
  await run(
    DictionaryBackfillStep.inlinedStylesheets,
    () => runDeferredMaintenance(termDictionaryDirs, (List<String> dirs) async {
      final InlinedStylesheetsReport r =
          await FushiDicts.ensureInlinedStylesheetMarkers(dirs);
      return (failed: r.failed, deferred: r.deferred);
    }),
  );
  if (headwordIndexes) {
    await run(
      DictionaryBackfillStep.headwordIndexes,
      () =>
          runDeferredMaintenance(termDictionaryDirs, (List<String> dirs) async {
            final HeadwordIndexReport r =
                await FushiDicts.ensureHeadwordIndexes(dirs);
            return (failed: r.failed, deferred: r.deferred);
          }),
    );
  }
}

/// 逐本维护 [dirs]，直到没有被推迟的：期间有词典在导入 / 删除（文件映射必须保持释放）时，
/// [pass] 从那一本起全部报 `deferred`，等那次操作结束再接着做剩下的。返回失败的目录。
Future<List<String>> runDeferredMaintenance(
  List<String> dirs,
  Future<({List<String> failed, List<String> deferred})> Function(
    List<String> dirs,
  )
  pass, {
  Future<void> Function() whenUsable = FushiDicts.whenMappingsUsable,
}) async {
  final List<String> failed = <String>[];
  List<String> rest = dirs;
  while (rest.isNotEmpty) {
    await whenUsable();
    final ({List<String> failed, List<String> deferred}) round = await pass(
      rest,
    );
    failed.addAll(round.failed);
    rest = round.deferred;
  }
  return failed;
}
