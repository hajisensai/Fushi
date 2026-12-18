import 'dart:async';
import 'dart:io';

import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/models/dictionary_directory.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/dictionary/dictionary_attached_data.dart';
import 'package:fushi/src/models/dictionary_download_controller.dart';
import 'package:fushi/src/models/dictionary_download_resume.dart';
import 'package:fushi/src/models/dictionary_format_upgrade.dart';
import 'package:fushi/src/models/dictionary_import_manager.dart';
import 'package:fushi/src/models/dictionary_lookup_service.dart';
import 'package:fushi/src/models/dictionary_page_mode.dart'
    show kDictBrowseFeatureEnabled;
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show showFushiConfirmDialog;
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_details_dialog.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 词典维护这一域（架构重构 F7 第二轮）：导入、启动期自动更新、重下重导、接手被系统回收的
/// 在途下载、删除，以及存量词典的磁盘格式升级与 redirect 标记补写。下载 / 更新任务的互斥
/// 锁（[dictionaryDownloadController]）也在这里。
///
/// 进程级，依赖经 [DictionaryServicesHost] 现取；改了引擎装载集合的操作经
/// [DictionaryLookupService] 重排引擎。Riverpod 侧经 `dictionaryMaintenanceProvider` 取。
class DictionaryMaintenanceService {
  DictionaryMaintenanceService(this._host, this._lookup);

  final DictionaryServicesHost _host;
  final DictionaryLookupService _lookup;

  DictionaryRepository get _dictRepo => _host.dictRepo;
  PreferencesRepository get _prefs => _host.prefsRepo;
  Directory get _resourceDirectory => _host.dictionaryResourceDirectory;

  /// 导入器绑当代词典仓库与资源根：每次导入现建（它不持有状态），换代后不会拿着上一代的
  /// 仓库写。
  DictionaryImportManager get _importManager => DictionaryImportManager(
    dictRepo: _dictRepo,
    resourceDirectory: _resourceDirectory,
    formats: _host.dictionaryFormats,
  );

  /// BUG-1499 / BUG-1500：词典下载/更新任务的所有权持有者。挂在进程级的本服务上而不是
  /// 词典页的 State 上，任务因此不随进度对话框的开关而生死——用户可以把进度框收起来
  /// 回去用 app，下载照跑；也因此它能成为「手动下载」与「启动静默自动更新」两条流程
  /// 的**唯一互斥点**（两条流程的导入共用同一个 `import_temp` 暂存目录，并发会互删）。
  ///
  /// BUG-2188：结果展示注入成 [_presentDictionaryOutcome]——带全文诊断的失败改走
  /// 「错误详情」框（可滚动、可选中、一键复制），不再只发一条被系统截成两行且不可
  /// 复制的原生 toast。
  late final DictionaryDownloadController dictionaryDownloadController =
      DictionaryDownloadController(showOutcome: _presentDictionaryOutcome);

  /// 词典任务结果的展示。有 `details` 且拿得到全局上下文时弹「错误详情」框，
  /// 否则退回 toast（启动早期 / 无 Navigator 时仍必须送达，不能静默丢弃）。
  void _presentDictionaryOutcome(DictionaryDownloadOutcome outcome) {
    final String? details = outcome.details;
    final BuildContext? context = _host.navigatorKey.currentContext;
    if (details != null && context != null) {
      unawaited(
        showErrorDetails(context, title: outcome.message, error: details),
      );
      return;
    }
    FushiToast.show(
      msg: outcome.message,
      severity: outcome.severity,
      toastLength: outcome.toastLength,
    );
  }

  /// 本进程是否已经跑过一轮 [_migrateDictionaryRedirectFlags]。
  bool _redirectFlagsMigrated = false;

  /// 本进程是否已经跑过一轮 [_ensureInlinedStylesheetMarkers]。
  bool _inlinedStylesheetsEnsured = false;

  /// 本进程是否已经跑过一轮 [_ensureHeadwordIndexes]。
  bool _headwordIndexesEnsured = false;

  /// 后台补建翻阅键表（[_ensureHeadwordIndexes]）每跑完一轮 +1：停在词典翻阅页上的用户
  /// 不用离开再进，「索引建立中」的词典就地变成可翻阅。静态：只有一个维护服务实例，
  /// 翻阅页不该为了监听它去构造整套服务。
  static final ValueNotifier<int> headwordIndexesRevision = ValueNotifier<int>(
    0,
  );

  /// 本进程是否已经跑过启动期那一轮 [_upgradeDictionaryFormats]。
  bool _dictFormatUpgradeStarted = false;

  /// 正在跑的那一轮（启动期或词典页按钮发起的）；同一时刻只跑一轮。
  Future<void>? _dictFormatUpgradeRunning;

  /// 还停在旧格式、可以升级的词典本数（词典页据此显示升级入口；0 = 不显示）。
  final ValueNotifier<int> dictFormatUpgradePending = ValueNotifier<int>(0);

  /// 启动期（首帧之后）的词典维护：先检查存量词典的磁盘格式（有待升级的问用户），再
  /// 补写 redirect 标记、补写 styles.css 的「已内联样式表」标记，最后补建翻阅键表。串行：
  /// 都逐本读词典，并发只会互相抢 IO；升级在前，后几步读到的就是升级后的记录文件。只挂在
  /// 主进程 init 路径上（查词弹窗进程不跑）。
  Future<void> runStartupMaintenance() async {
    await WidgetsBinding.instance.endOfFrame;
    if (!_dictFormatUpgradeStarted) {
      _dictFormatUpgradeStarted = true;
      await _upgradeDictionaryFormats(fromUser: false);
    }
    await _migrateDictionaryRedirectFlags();
    await _ensureInlinedStylesheetMarkers();
    if (kDictBrowseFeatureEnabled) {
      await _ensureHeadwordIndexes();
    }
  }

  /// 词典页「升级」按钮：用户点按钮本身就是同意，不再弹确认框。
  Future<void> upgradeDictionaryFormatsNow() =>
      _upgradeDictionaryFormats(fromUser: true);

  /// 存量词典升级到当前磁盘格式，编排见 [DictionaryFormatUpgradeCoordinator]：先不占
  /// 词典写锁静默检查（常态启动到此为止，不挡下载 / 自动更新，旧式词典一个字节都不
  /// 写）；有待升级的先征得用户同意（拍板台 pr3554）——启动期弹一次确认框（点过「以后
  /// 再说」就不再弹，只在词典页留入口），词典页按钮直接算同意；同意了才占写锁、亮状态
  /// 行升级，升级过就异步重载引擎让新格式生效、重载后静默补跑一遍清旧文件。失败 /
  /// 不适用只记日志（词典仍按旧格式可用）。
  Future<void> _upgradeDictionaryFormats({required bool fromUser}) {
    final Future<void>? running = _dictFormatUpgradeRunning;
    if (running != null) return running;
    final Future<void> run = _runDictionaryFormatUpgrade(
      fromUser: fromUser,
    ).whenComplete(() => _dictFormatUpgradeRunning = null);
    _dictFormatUpgradeRunning = run;
    return run;
  }

  Future<void> _runDictionaryFormatUpgrade({required bool fromUser}) async {
    try {
      final DictionaryFormatUpgradeRun result =
          await DictionaryFormatUpgradeCoordinator(
            controller: dictionaryDownloadController,
            dictDirs: () => <String>[
              for (final Dictionary d in _dictRepo.dictionaries)
                path.join(_resourceDirectory.path, d.name),
            ],
            tidy: FushiDicts.tidyDictionaryFormats,
            upgrade: FushiDicts.upgradeDictionaryFormats,
            confirm: fromUser ? (_) async => true : _confirmDictFormatUpgrade,
            reload: _lookup.reloadEngine,
            settleOldEngine: FushiDicts.whenBackgroundBorrowsSettled,
            message: (int done, int total) =>
                t.dict_upgrade_format_progress(done: done, total: total),
            log: (String tag, Object info) =>
                ErrorLogService.instance.log(tag, info),
          ).run();
      final FushiDictUpgradeReport? cleanup = result.cleanup;
      final FushiDictUpgradeReport? upgraded = result.upgrade;
      dictFormatUpgradePending.value = cleanup != null
          ? cleanup.pending.length
          : upgraded != null
          ? upgraded.failed.length
          : result.pending.length;
      if (upgraded != null && upgraded.anyUpgraded) {
        debugPrint(
          '[Fushi] dictionary format upgraded: '
          '${upgraded.upgraded.map(path.basename).join(', ')}',
        );
      }
    } on Exception catch (e, stack) {
      // 升级的业务失败（读写词典文件）只记日志，下次启动再试；词典引擎加载失败是 Error，抛到
      // zone 总出口（BUG-5633）。
      ErrorLogService.instance.log(
        DictionaryFormatUpgradeCoordinator.logTag,
        e,
        stack,
      );
    }
  }

  /// 启动期的升级确认框。点过「以后再说」的不再弹（词典页的入口照常在）；没有可用的
  /// 界面上下文时不升级（下次启动再问）。
  Future<bool> _confirmDictFormatUpgrade(int pendingCount) async {
    if (_prefs.dictFormatUpgradePromptDismissed) return false;
    final BuildContext? context = _host.navigatorKey.currentContext;
    if (context == null || !context.mounted) return false;
    final bool accepted = await showFushiConfirmDialog(
      context: context,
      icon: FushiIcons.upgrade,
      title: t.dict_upgrade_format_prompt_title,
      message: t.dict_upgrade_format_prompt_body(count: pendingCount),
      confirmLabel: t.dict_upgrade_format_prompt_confirm,
      cancelLabel: t.dict_upgrade_format_prompt_later,
      barrierDismissible: false,
    );
    if (!accepted) await _prefs.setDictFormatUpgradePromptDismissed();
    return accepted;
  }

  /// 给存量释义词典补写 `redirect_glossary.flag`（[FushiDicts.ensureRedirectFlags]）。
  ///
  /// 装载只读这份标记、不扫描（扫描是整本、单本最多约 1 s）；缺标记的旧词典在查词时
  /// 只能逐条检测纯重定向 glossary。这里在首帧之后逐本放到后台 isolate 补写，下一次
  /// 装载词典时生效。已有有效标记的由原生侧直接返回，第二次启动起基本零成本。
  /// 与删 / 覆盖词典的串行化在 [FushiDicts.ensureRedirectFlags] 里（借用账本 + 映射
  /// 释放作用域内不开新扫描）；本轮被推迟的下次启动再补。失败只记日志。
  Future<void> _migrateDictionaryRedirectFlags() async {
    if (_redirectFlagsMigrated) return;
    _redirectFlagsMigrated = true;
    try {
      final List<String> dirs = <String>[
        for (final Dictionary d in _dictRepo.dictionaries)
          if (d.type == DictionaryType.term)
            path.join(_resourceDirectory.path, d.name),
      ];
      if (dirs.isEmpty) return;
      final FushiRedirectFlagReport report =
          await FushiDicts.ensureRedirectFlags(dirs);
      final List<String> unreadable = <String>[
        for (final String dir in report.unreadable)
          // 扫描途中被删掉的目录读不了是正常的，不记。
          if (await Directory(dir).exists()) path.basename(dir),
      ];
      if (unreadable.isNotEmpty) {
        ErrorLogService.instance.log(
          'AppModel.redirectFlagMigration',
          'redirect_glossary.flag 补写失败（读不了）: ${unreadable.join(', ')}',
        );
      }
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('AppModel.redirectFlagMigration', e, stack);
    }
  }

  /// 给存量 MDX 类词典的 `styles.css` 补写第一行的「已内联样式表」标记
  /// （[FushiDicts.ensureInlinedStylesheetMarkers]）。弹窗据此跳过释义里指向已内联样式表的
  /// `<link>`，不再去媒体库取一个不存在的文件（404）。
  ///
  /// 新导入的词典由导入端写好，这里只补之前导入的。没有 styles.css / 已有标记的原生侧只
  /// 读一个文件就返回，非简单词典（Yomitan 等）报不适用、不动，第二次启动起基本零成本。
  /// 标记在下一次装载词典时生效（本轮不重载引擎）。串行化与推迟规则同
  /// [_migrateDictionaryRedirectFlags]；本轮推迟的下次启动再补。失败只记日志——没补上的
  /// 词典弹窗照旧去取、照旧 404，渲染不受影响。
  Future<void> _ensureInlinedStylesheetMarkers() async {
    if (_inlinedStylesheetsEnsured) return;
    _inlinedStylesheetsEnsured = true;
    try {
      final List<String> dirs = <String>[
        for (final Dictionary d in _dictRepo.dictionaries)
          if (d.type == DictionaryType.term)
            path.join(_resourceDirectory.path, d.name),
      ];
      if (dirs.isEmpty) return;
      final InlinedStylesheetsReport report =
          await FushiDicts.ensureInlinedStylesheetMarkers(dirs);
      final List<String> failed = <String>[
        for (final String dir in report.failed)
          // 途中被删掉的目录失败是正常的，不记。
          if (await Directory(dir).exists()) path.basename(dir),
      ];
      if (failed.isNotEmpty) {
        ErrorLogService.instance.log(
          'AppModel.inlinedStylesheets',
          'styles.css 已内联样式表标记补写失败: ${failed.join(', ')}',
        );
      }
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('AppModel.inlinedStylesheets', e, stack);
    }
  }

  /// 给存量释义词典补建翻阅键表 `headwords.index`（[FushiDicts.ensureHeadwordIndexes]，
  /// spec 2026-12-10-mdx-browse-mode §4.4）。
  ///
  /// 新导入的词典由导入端顺手写好，这里只补 batch 1 之前导入的 / 键表失效的。逐本在
  /// 后台维护 isolate 里建（大辞林约 10 s），不占引擎 isolate、不挡查词；建好后下一次
  /// 翻阅调用直接可用，不重载引擎。已是最新的原生侧只核对头部就返回，非简单词典
  /// （Yomitan 等）看第一条记录就报不支持，第二次启动起基本零成本。串行化与推迟规则同
  /// [_migrateDictionaryRedirectFlags]；本轮推迟的下次启动再补。失败只记日志——翻阅页
  /// 对没建好的词典显示「索引未就绪」，查词不受影响。
  Future<void> _ensureHeadwordIndexes() async {
    if (_headwordIndexesEnsured) return;
    _headwordIndexesEnsured = true;
    try {
      final List<String> dirs = <String>[
        for (final Dictionary d in _dictRepo.dictionaries)
          if (d.type == DictionaryType.term)
            path.join(_resourceDirectory.path, d.name),
      ];
      if (dirs.isEmpty) return;
      final HeadwordIndexReport report = await FushiDicts.ensureHeadwordIndexes(
        dirs,
      );
      final List<String> failed = <String>[
        for (final String dir in report.failed)
          // 建索引途中被删掉的目录失败是正常的，不记。
          if (await Directory(dir).exists()) path.basename(dir),
      ];
      if (failed.isNotEmpty) {
        ErrorLogService.instance.log(
          'AppModel.headwordIndex',
          'headwords.index 补建失败: ${failed.join(', ')}',
        );
      }
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('AppModel.headwordIndex', e, stack);
    } finally {
      headwordIndexesRevision.value++;
    }
  }

  // ── dictionary import (delegated to DictionaryImportManager) ────────

  Future<void> importDictionaryFromDirectory({
    required Directory directory,
    required ValueNotifier<String> progressNotifier,
    required ValueNotifier<int?> countNotifier,
    required ValueNotifier<int?> totalNotifier,
    required Function() onImportSuccess,
    VoidCallback? onMemoryError,
  }) => _importManager.importFromDirectory(
    directory: directory,
    progressNotifier: progressNotifier,
    countNotifier: countNotifier,
    totalNotifier: totalNotifier,
    onImportSuccess: onImportSuccess,
    lowMemoryMode: _prefs.lowMemoryMode,
    onMemoryError: onMemoryError,
  );

  Future<void> importDictionary({
    required File file,
    required ValueNotifier<String> progressNotifier,
    required Function() onImportSuccess,
    List<File> cssFiles = const [],
    List<Directory> fontDirs = const [],
    VoidCallback? onMemoryError,
    // TODO-609：在线更新走 force=true（同名直接重导）+ sourceOverride（catalog 的
    // 下载/index URL 回填来源）。默认 null/false，本地导入向后兼容、行为不变。
    bool forceReplaceExisting = false,
    Map<String, String>? sourceOverride,
    // BUG-1595：更新入口传入被点击的词典作显式替换目标——新包标题变化（如标题
    // 携带版本号）时仍替换该目标而非按 title 误判成新增。普通导入不传，行为不变。
    Dictionary? replaceTarget,
  }) async {
    try {
      await _importManager.importFromFile(
        file: file,
        progressNotifier: progressNotifier,
        onImportSuccess: onImportSuccess,
        lowMemoryMode: _prefs.lowMemoryMode,
        cssFiles: cssFiles,
        fontDirs: fontDirs,
        onMemoryError: onMemoryError,
        forceReplaceExisting: forceReplaceExisting,
        sourceOverride: sourceOverride,
        replaceTarget: replaceTarget,
      );
    } finally {
      // BUG-1492：词典集合变了，已经渲染在屏上的查词结果还停在旧集合上。缓存失效由
      // _dictRepo 的写/删路径负责，这里只负责把「重查一次」推给已打开的查词页/弹窗，
      // 与 delete / reorder 路径对称（BUG-355）。失败回滚也会重装引擎，旧查询结果需要重查。
      _host.requestDictionarySearchAgain();
    }
  }

  // ── dictionary auto-update (TODO-861③, ported from Hoshi 94d0c41) ────

  /// TODO-861③：启动时 check-due 自动更新词典（前台、静默、不弹错）。先用纯函数
  /// [shouldAutoUpdateDictionaries] 守门（未开 / 未到期 / 无可更新 / 正忙 → 直接
  /// 返回），再逐本拉远端 index 比 revision、有新版才下载 force 重导。**失败不中断
  /// 整批**（逐本 try/catch 收集失败）；整批检查完成（无新版也算完成）才写
  /// `lastDictionaryUpdateAt`，任一本检查/重导失败则不推进时间，留待下次启动重试。
  /// 复用手动更新同款「下载→force 重导（保留 order/hidden/collapsed）」链路。
  ///
  /// BUG-1500：整批跑在 [dictionaryDownloadController] 的互斥 `run` 里。此前的再入
  /// 守卫是本类私有的 `_autoUpdateInProgress`，而手动下载用的是词典页私有的
  /// `_isDownloading`——两个 bool 互不感知，用户在词典页点「更新」的同时启动 hook 正
  /// 在静默更新同一本词典时，两条流程会同时使用**同一个** `<资源目录>/import_temp`
  /// 暂存目录，后者的 `deleteSync(recursive: true)` 直接把前者正在写的暂存删掉；更糟
  /// 的是两边都会「删旧目录 + 删 meta 再 publish」，交错执行能落成「旧的已删、新的没
  /// 落地」。收进同一把锁后，谁先谁独占，另一条直接跳过（自动更新本就是 check-due，
  /// 跳过一轮下次启动重来，零损失）。
  Future<void> maybeAutoUpdateDictionaries() async {
    if (!_prefs.autoUpdateDictionaries) return;
    final List<Dictionary> updatable = _dictRepo.dictionaries
        .where((Dictionary d) => d.isUpdatable)
        .toList();
    if (!shouldAutoUpdateDictionaries(
      now: DateTime.now(),
      lastUpdate: _prefs.lastDictionaryUpdateAt,
      interval: _prefs.dictionaryUpdateInterval,
      hasUpdatable: updatable.isNotEmpty,
      isBusy: dictionaryDownloadController.isBusy,
    )) {
      return;
    }
    await dictionaryDownloadController.run(
      initialMessage: t.dict_update_checking,
      body: (DictionaryDownloadJob job) async {
        int completedCount = 0;
        for (final Dictionary dictionary in updatable) {
          // 用户在状态行/进度框里按了取消 → 本间边界停整批（当前这本已完整发布）。
          if (job.isCancelled) break;
          try {
            job.markDownloadPhase();
            job.message.value = t.dict_update_checking;
            final DictionaryRemoteIndexResult remote =
                await DictionaryUpdateService.fetchRemoteIndexResult(
                  dictionary.indexUrl,
                );
            if (!remote.succeeded) {
              debugPrint(
                '[Fushi] auto dict update could not check '
                '${dictionary.name}',
              );
              continue;
            }
            if (!DictionaryUpdateService.needsUpdate(
              dictionary.revision,
              remote.revision,
            )) {
              completedCount++;
              continue;
            }
            await redownloadAndReimportDictionary(dictionary, remote, job);
            completedCount++;
          } on Exception catch (e, stack) {
            if (DictionaryDownloadController.isCancellation(e)) break;
            // 单本失败不中断其余（移植 Hoshi 的 failures-collect 语义）。
            ErrorLogService.instance.log(
              'AppModel.autoUpdateDictionary',
              e,
              stack,
            );
            debugPrint(
              '[Fushi] auto dict update failed for '
              '${dictionary.name}: $e',
            );
          }
        }
        // BUG-1281：检查成功且无需更新也是完整成功；旧逻辑只在真正重导过词典时写
        // 时间，导致长期没有新版的用户永远显示“从未”并在每次启动重复联网。
        if (didCompleteDictionaryAutoUpdateBatch(
          totalCount: updatable.length,
          completedCount: completedCount,
        )) {
          await _prefs.setLastDictionaryUpdateAt(DateTime.now());
        }
        // 静默路径：不弹结果 toast（TODO-861③ 的原语义，失败也不打扰）。
        return null;
      },
    );
  }

  /// 静默下载 + force 重导单本词典（复用手动链路语义：保留 order/hidden/collapsed，
  /// 回填 isUpdatable/URL 来源）。进度写进 [job] 的 notifier，让「后台正在更新什么」
  /// 在词典页状态行 / 进度框里可见且可取消（下载阶段）。
  ///
  /// BUG-2707：下载地址与回写来源都取自 [remote]（远端 index 声明的新版地址），
  /// 本地记录的旧 downloadUrl 可能钉在旧版本目录，拿它下载等于重导旧包。
  ///
  /// 公开给桌面 CLI 的 `dict update`（`ctl_dictionary_routes.dart`）复用，与启动期
  /// 自动更新同一条「下载 → 显式替换目标重导」链路，不另写一套。
  Future<void> redownloadAndReimportDictionary(
    Dictionary dictionary,
    DictionaryRemoteIndexResult remote,
    DictionaryDownloadJob job,
  ) async {
    final Directory tempDir = Directory(
      path.join(_resourceDirectory.path, 'auto_update_temp'),
    );
    try {
      job.markDownloadPhase();
      job.progress.value = 0;
      job.message.value = t.dict_update_updating(name: dictionary.name);
      final Map<String, String> sourceOverride = remote.updatedSourceMetadata(
        localDownloadUrl: dictionary.downloadUrl,
        localIndexUrl: dictionary.indexUrl,
      );
      final File zipFile = await DictionaryDownloader.download(
        url: remote.resolveDownloadUrl(dictionary.downloadUrl),
        tempDir: tempDir,
        progressNotifier: job.progress,
        cancelToken: job.cancelToken,
        // BUG-3887 续：iOS 进程被回收后新进程据此接着下、按同一配方重导。
        handoffPayload: DictionaryImportRecipe.update(
          name: dictionary.effectiveDisplayName,
          replaceTargetName: dictionary.name,
          sourceOverride: sourceOverride,
          forceReplaceExisting: true,
        ).toPayload(),
      );
      job.markImportPhase();
      job.progress.value = 0;
      await importDictionary(
        file: zipFile,
        progressNotifier: job.message,
        onImportSuccess: () {},
        forceReplaceExisting: true,
        // BUG-1595：自动更新替换的就是这本——远端包哪怕改了标题（title 携带版本
        // 号等）也不允许按 title 误判成新增、旧本残留。
        replaceTarget: dictionary,
        sourceOverride: sourceOverride,
      );
    } finally {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    }
  }

  /// BUG-3887 续：接手上一个进程留下的在途词典下载（iOS 系统后台会话；其余平台没有
  /// [dictionaryDownloadRecovery]，直接返回）。
  ///
  /// 进程是被系统回收的，传输却还在守护进程里跑（或已经下完落盘）：在这里接回来，
  /// 按随下载持久化的 [DictionaryImportRecipe] 走与原流程同一条 [importDictionary]。
  /// 导入要等 app 回到前台再跑——系统把 app 唤醒到后台只给几十秒，导入「导新 → 删旧
  /// → publish」中途被杀会把旧词典删掉。
  Future<void> resumeInterruptedDictionaryDownloads() async {
    final DictionaryDownloadRecovery? recovery = dictionaryDownloadRecovery;
    if (recovery == null) return;
    final List<AdoptedDictionaryDownload> adopted = await recovery();
    if (adopted.isEmpty) return;
    await _untilAppResumed();
    await dictionaryDownloadController.resumeAdoptedDownloads(
      adopted: adopted,
      resolve: (DictionaryDownloadHandoff handoff) =>
          resumableDictionaryImportFor(
            handoff: handoff,
            installed: _dictRepo.dictionaries,
            importer:
                ({
                  required File file,
                  required ValueNotifier<String> progressNotifier,
                  required DictionaryImportRecipe recipe,
                  required Dictionary? replaceTarget,
                }) => importDictionary(
                  file: file,
                  progressNotifier: progressNotifier,
                  onImportSuccess: () {},
                  forceReplaceExisting: recipe.forceReplaceExisting,
                  sourceOverride: recipe.sourceOverride,
                  replaceTarget: replaceTarget,
                ),
          ),
    );
  }

  /// 等 app 处于前台（已在前台立即返回）。
  static Future<void> _untilAppResumed() {
    final AppLifecycleState? state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) {
      return Future<void>.value();
    }
    final Completer<void> resumed = Completer<void>();
    late final AppLifecycleListener listener;
    listener = AppLifecycleListener(
      onResume: () {
        listener.dispose();
        if (!resumed.isCompleted) resumed.complete();
      },
    );
    return resumed.future;
  }

  Future<void> deleteDictionaries() async {
    try {
      await _host.clearDictionaryHistory();

      // 删本机行之前取它们的位置与开关，交给同名的服务器目录行接手。
      final List<({String name, int order, bool hidden})> released =
          <({String name, int order, bool hidden})>[
            for (final Dictionary d in _dictRepo.dictionaries)
              DictionaryRepository.catalogHandoverOf(d),
          ];
      // Commit the deletion before publishing an empty dictionary set and
      // rebuilding the engine. This must precede directory removal so native
      // mmap views are released first (BUG-171 / BUG-1756).
      await _dictRepo.clearDictionaryMetadata();
      await _prefs.forgetDictBrowseDictionaries(<String>[
        for (final ({String name, int order, bool hidden}) r in released)
          r.name,
      ]);
      // 同 [deleteDictionary]：被删的本机词典遮住的目录行——host 上已没有的忘掉，
      // 还在的接手本机行的位置与开关。
      await _dictRepo.releaseCatalogRowsOf(released);

      // 逐个条目删而不是删掉资源根本身：隔离区（删不掉时的落脚点）建在被删目录的
      // 父级，只有这样它才落在资源根下、被启动清理扫到。根目录保留，省掉 recreate。
      if (_resourceDirectory.existsSync()) {
        for (final FileSystemEntity entity in _resourceDirectory.listSync()) {
          if (entity is Directory) {
            await deleteDictionaryDirectory(
              entity,
              reloadEngine: _lookup.requestEngineReschedule,
            );
          } else {
            try {
              entity.deleteSync();
            } catch (e, stack) {
              ErrorLogService.instance.log(
                'deleteDictionaries.entry',
                e,
                stack,
              );
            }
          }
        }
      } else {
        _resourceDirectory.createSync(recursive: true);
      }
      // 附属数据（词典自带设置页存下的选项等）跟着词典一起删；与对端经互联删词典同一个实现。
      await DictionaryAttachedData.instance.forgetAll();
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('deleteDictionaries', e, stack);
      FushiToast.show(
        msg: t.dictionaries_delete_failed,
        severity: ToastSeverity.error,
      );
    } finally {
      _host.requestDictionarySearchAgain();
    }
  }

  Future<void> deleteDictionary(Dictionary dictionary) async {
    try {
      await _host.clearDictionaryHistory();
      // 删本机行之前取它此刻的位置与开关（[dictionary] 可能是旧快照），交给同名的
      // 服务器目录行接手。
      final ({String name, int order, bool hidden}) released =
          DictionaryRepository.catalogHandoverOf(
            _dictRepo.dictionaries.firstWhere(
              (Dictionary d) => d.name == dictionary.name,
              orElse: () => dictionary,
            ),
          );
      // 顺序不可交换（BUG-1756）：撤 meta 必须先于删目录。
      // [DictionaryRepository.deleteDictionaryMeta] 是「移除内存 cache + 触发
      // _onCacheRebuild（= _lookup.requestEngineReschedule，引擎重载到不含这本的集合，
      // 连带释放它的 mmap view）+ 清查词缓存 + 删 DB 行」的原子动作。
      //
      // 旧实现绕开它直打 `_database.deleteDictionaryMeta`：DB 行没了、引擎却还
      // 攥着这本词典的文件映射，紧接着的 deleteSync 在 Windows 上必抛
      // ERROR_USER_MAPPED_FILE → catch 弹「删除失败」，而 cache 移除与引擎重载
      // 全在抛出点之后、永不执行。用户看到的就是「提示删除失败，重启后词典却没了」。
      await _dictRepo.deleteDictionaryMeta(dictionary.name);
      // 词典翻阅里按词典名存的设置（隐藏前缀、竖排）随词典一起删：不然同名重新导入的
      // 词典会凭空继承旧设置。
      await _prefs.forgetDictBrowseDictionaries(<String>[dictionary.name]);
      // 本机那本遮住的同名目录行（各 host，含不查词的）：host 上也已经没有的忘掉，
      // 否则删完冒出一条开着开关、只能「忘掉」的「服务器上已没有」残行；host 上还在
      // 的留着（这本词典就此只在服务器上），并接手本机行的位置与开关——遮住期间它们
      // 不参与重编号，序号早已过时（[DictionaryRepository.releaseCatalogRowsOf]）。
      await _dictRepo.releaseCatalogRowsOf(
        <({String name, int order, bool hidden})>[released],
      );

      await deleteDictionaryDirectory(
        Directory(path.join(_resourceDirectory.path, dictionary.name)),
        // 删完把剩下的词典装回引擎（释放映射时整个引擎被清空了）。
        reloadEngine: _lookup.requestEngineReschedule,
      );
      // 附属数据（词典自带设置页存下的选项等）跟着这本词典一起删，与对端经互联删词典
      // （LibraryHostDependencies.dictionaryDeletedCleanup）是同一个实现。覆盖导入 / 更新
      // 不走这里，选项留着。
      await DictionaryAttachedData.instance.forget(dictionary.name);
      // 不再把删除传播到远端（BUG-086 / BUG-1566 那套已退役，BUG-2762）：两条同步
      // 通道都不再自动并集同步词典，远端那份不会被下一轮拉回来；它是用户经设置页
      // 「词典 · 传输」显式放上去的备份，本地删一本不该连坐删掉它。
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('deleteDictionary', e, stack);
      FushiToast.show(
        msg: t.dictionary_delete_failed,
        severity: ToastSeverity.error,
      );
    } finally {
      _host.requestDictionarySearchAgain();
    }
  }

  /// 启动期的后台词典任务（TODO-861③ / BUG-3887 续）：先接手上一个进程留下的在途词典
  /// 下载（iOS 进程被系统回收），再跑 check-due 自动更新——两者共用
  /// [dictionaryDownloadController] 的互斥锁，自动更新先抢到锁会让接手白等一轮。失败自吞
  /// + 记日志，绝不中断调用方（app 初始化 fire-and-forget 地调）。
  Future<void> resumeAndAutoUpdate() async {
    try {
      await resumeInterruptedDictionaryDownloads();
    } catch (e, s) {
      ErrorLogService.instance.log(
        'AppModel.resumeInterruptedDictionaryDownloads',
        e,
        s,
      );
    }
    try {
      await maybeAutoUpdateDictionaries();
    } on Exception catch (e, s) {
      ErrorLogService.instance.log(
        'AppModel.maybeAutoUpdateDictionaries',
        e,
        s,
      );
    }
  }

  /// 进程收尾。
  void dispose() {
    dictionaryDownloadController.dispose();
    dictFormatUpgradePending.dispose();
  }
}
